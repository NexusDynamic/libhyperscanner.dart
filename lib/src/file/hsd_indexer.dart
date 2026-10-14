import 'dart:async';
import 'dart:typed_data';

import 'package:signal_core/signal_core.dart';

import '../protocol/config.dart';
import '../protocol/config_defs.dart';
import '../protocol/events.dart';
import '../protocol/stream_parser.dart';
import 'hsd_index.dart';

const int _nl = 0x0A;
const int _charC = 0x43;
const int _charE = 0x45;

/// Places a regular port's samples on its unwrapped 8-bit counter, like
/// the Python viewer's `PortClock`: a step of 0 counts as a full wrap of
/// lost samples.
class _PortClock {
  /// Ordinal of the last sample, -1 before the first.
  int ordinal;

  /// Raw counter of the last sample, -1 before the first.
  int lastSampleIdx;

  /// Values of the last sample, for interpolating gaps.
  final Float64List lastRow;

  _PortClock(int channelCount, {this.ordinal = -1, this.lastSampleIdx = -1})
    : lastRow = Float64List(channelCount);

  /// Advance to the sample with counter [sampleIdx] and return the step:
  /// 1 for the next sample, more when samples were lost.
  int advance(int sampleIdx) {
    var step = 1;
    if (lastSampleIdx >= 0) {
      step = (sampleIdx - lastSampleIdx) % 256;
      if (step == 0) step = 256;
    }
    ordinal += step;
    lastSampleIdx = sampleIdx;
    return step;
  }
}

/// Write the [k]th of [step - 1] interpolated rows between [from] and [to]
/// into [out].
void _interpolate(
  Float64List from,
  Float64List to,
  int k,
  int step,
  Float64List out,
  int n,
) {
  final f = k / step;
  for (var c = 0; c < n; c++) {
    out[c] = from[c] + (to[c] - from[c]) * f;
  }
}

/// State of a regular port at the start of a chunk, enough to decode the
/// chunk on its own.
class HsdPortChunkState implements StreamChunkSpan {
  /// Ordinal of the last sample before the chunk.
  final int ordinal;

  /// Raw counter of the last sample before the chunk.
  final int lastSampleIdx;

  /// Values of the last sample before the chunk.
  final Float64List lastRow;

  /// Ordinals in the chunk (including interpolated ones).
  @override
  int length = 0;

  HsdPortChunkState(this.ordinal, this.lastSampleIdx, this.lastRow);

  @override
  int get firstOrdinal => ordinal + 1;
}

/// A byte range of the file that starts and ends on a line boundary, with
/// the parser state at its start.
class HsdChunk implements SignalChunk {
  final int index;
  @override
  final int offset;
  @override
  final int length;

  /// Reference sample index at the start.
  final int sampleRefIdx;

  /// Number of mid-file configuration lines applied before the chunk.
  final int configVersion;

  /// Whether the chunk itself contains configuration lines that affect
  /// decoding.
  bool changesConfig = false;

  /// State per regular port; null for ports without samples before the end
  /// of the chunk.
  final List<HsdPortChunkState?> ports = List.filled(numExtensionPorts, null);

  @override
  HsdPortChunkState? span(int stream) =>
      stream >= 0 && stream < ports.length ? ports[stream] : null;

  HsdChunk(
    this.index,
    this.offset,
    this.length,
    this.sampleRefIdx,
    this.configVersion,
  );
}

/// The first [n] values of [v], a view.
List<double> _view(List<double> v, int n) => v is Float32List
    ? Float32List.sublistView(v, 0, n)
    : Float64List.sublistView(v as Float64List, 0, n);

/// Decoded samples of one port within a chunk, per channel.
typedef HsdPortColumns = StreamColumns;

/// Decoded regular-port samples of one chunk, indexed by port.
typedef HsdChunkData = ChunkData;

class _PortState {
  final HsdPortIndex info;
  final SamplePrecision precision;
  final _PortClock? clock;
  final SummaryPyramid? pyramid;

  // Irregular samples, grown by doubling.
  Float64List times = Float64List(0);
  List<List<double>> values = const [];

  _PortState(this.info, this.precision)
    : clock = info.regular ? _PortClock(info.channelCount) : null,
      pyramid = info.regular ? SummaryPyramid(info.channelCount) : null {
    if (!info.regular) {
      times = Float64List(64);
      values = [
        for (var c = 0; c < info.channelCount; c++) precision.column(64),
      ];
    }
  }

  void addIrregular(double t, Float64List row) {
    final n = info.length;
    if (n == times.length) {
      times = Float64List(n * 2)..setRange(0, n, times);
      values = [
        for (final v in values) precision.column(n * 2)..setRange(0, n, v),
      ];
    }
    times[n] = t;
    for (var c = 0; c < values.length; c++) {
      values[c][n] = row[c];
    }
    info.length = n + 1;
  }
}

/// Indexes an .hsd file in one sequential pass: splits it into chunks on
/// line boundaries, records the parser state at the start of each chunk and
/// builds a summary pyramid per regular port.
///
/// Afterwards any chunk can be decoded on its own with [decodeChunk].
class HsdIndexer implements HsSampleSink, ChunkedSignalIndex {
  final ByteSource source;

  /// Target chunk size in bytes.
  final int chunkBytes;

  late final HsStreamParser _parser = HsStreamParser.hsd(sink: this);

  /// Header lines, replayed to configure a chunk decoder.
  final List<String> headerLines = [];

  /// Mid-file configuration lines that affect decoding, in file order.
  final List<String> configLines = [];

  @override
  final List<HsdChunk> chunks = [];
  final List<_PortState?> _ports = List.filled(numExtensionPorts, null);
  final List<HsEvent> events = [];
  final List<HsdGap> gaps = [];

  int _headerEvents = 0;
  int _indexedBytes = 0;
  bool _complete = false;
  bool _randomAccess = true;
  final Stopwatch _clock = Stopwatch();
  Float64List _row = Float64List(64);
  HsdChunk? _current;

  final Map<int, HsConfig> _configCache = {};

  /// How decoded samples are kept.
  final SamplePrecision precision;

  HsdIndexer(
    this.source, {
    this.chunkBytes = 1 << 20,
    this.precision = SamplePrecision.exact,
  });

  @override
  bool get complete => _complete;

  int get indexedBytes => _indexedBytes;

  HsConfig get config => _parser.config;

  int get refPortIdx => _parser.config.device.sampleRefPortIdx;

  double get refRate {
    final p = refPortIdx;
    if (p < 0) return 0;
    return _parser.config.port(p).samplingRate.toDouble();
  }

  /// Summary pyramid of a regular port, or null.
  @override
  SummaryPyramid? pyramid(int portIdx) => _ports[portIdx]?.pyramid;

  /// Index info of a port, or null if it has no samples yet.
  HsdPortIndex? port(int portIdx) => _ports[portIdx]?.info;

  @override
  HsdPortIndex? stream(int stream) => port(stream);

  /// A snapshot of what is known so far. Lists are views of the indexer's
  /// state, so take a new snapshot to see later progress.
  HsdIndex snapshot() {
    final ports = <int, HsdPortIndex>{};
    final irregular = <int, HsdIrregularSamples>{};
    for (final s in _ports) {
      if (s == null) continue;
      ports[s.info.portIdx] = s.info.copy();
      if (!s.info.regular) {
        final n = s.info.length;
        irregular[s.info.portIdx] = HsdIrregularSamples(
          s.info.portIdx,
          Float64List.sublistView(s.times, 0, n),
          [for (final v in s.values) _view(v, n)],
        );
      }
    }
    return HsdIndex(
      name: source.name,
      fileLength: source.length,
      indexedBytes: _indexedBytes,
      complete: _complete,
      randomAccess: _randomAccess,
      config: _parser.config,
      refPortIdx: refPortIdx,
      refRate: refRate,
      ports: ports,
      irregular: irregular,
      events: ListPrefix(events, events.length),
      gaps: ListPrefix(gaps, gaps.length),
      corruptSampleCount: _parser.corruptSampleCount,
      elapsed: _clock.elapsed,
    );
  }

  /// Index the whole file. [onChunk] is called after each chunk; indexing
  /// stops early when [cancelled] returns true. After every [yieldEvery] of
  /// work the event loop gets a turn, so requests on a partial index can be
  /// served (and, on the web's main thread, frames drawn).
  Future<void> run({
    void Function()? onChunk,
    bool Function()? cancelled,
    Duration yieldEvery = const Duration(milliseconds: 50),
  }) async {
    _clock.start();
    final length = source.length;
    final headerEnd = await _readHeader();
    final header = HsConfig();
    for (final line in headerLines) {
      header.parseCommand(line);
    }
    _randomAccess = header.device.asciiDataFormat;
    _process(_parser.add(await source.read(0, headerEnd)));
    _indexedBytes = headerEnd;

    var pos = headerEnd;
    Uint8List carry = Uint8List(0);
    var carryOffset = headerEnd;
    final sinceYield = Stopwatch()..start();
    // Read one block ahead, so reading overlaps parsing where reads are
    // asynchronous (a web Blob).
    Future<Uint8List>? next = pos < length
        ? source.read(pos, chunkBytes)
        : null;
    while (next != null) {
      if (cancelled?.call() ?? false) {
        next.ignore();
        return;
      }
      final block = await next;
      next = null;
      if (block.isEmpty) break;
      pos += block.length;
      if (pos < length) next = source.read(pos, chunkBytes);
      final buf = carry.isEmpty
          ? block
          : (Uint8List(carry.length + block.length)
              ..setRange(0, carry.length, carry)
              ..setRange(carry.length, carry.length + block.length, block));
      final atEnd = pos >= length;
      int cut;
      if (atEnd) {
        cut = buf.length;
      } else if (!_randomAccess) {
        // Binary samples cannot be split safely: the whole file is one
        // chunk, fed to the parser in pieces.
        cut = buf.length;
      } else {
        cut = buf.lastIndexOf(_nl) + 1;
        if (cut == 0) {
          // No line end yet (a very long malformed line): read more.
          carry = buf;
          continue;
        }
      }
      final bytes = Uint8List.sublistView(buf, 0, cut);
      if (_randomAccess || _current == null) {
        _startChunk(carryOffset, atEnd ? length - carryOffset : cut);
      }
      _process(_parser.add(bytes));
      if (atEnd) _process(_parser.close());
      _endChunk(_randomAccess ? cut : pos - _current!.offset);
      carry = Uint8List.sublistView(buf, cut);
      carryOffset += cut;
      _indexedBytes = carryOffset;
      onChunk?.call();
      if (sinceYield.elapsed >= yieldEvery) {
        // Let other work (e.g. isolate messages) run. Not after every
        // chunk: on the web a yield can cost a whole frame.
        await Future<void>.delayed(Duration.zero);
        sinceYield.reset();
      }
    }
    if (_current == null) {
      // Header only.
      _startChunk(headerEnd, 0);
      _process(_parser.close());
      _endChunk(0);
    }
    for (final s in _ports) {
      s?.pyramid?.finish();
    }
    _indexedBytes = length;
    _complete = true;
    _clock.stop();
    onChunk?.call();
  }

  /// Read the header lines and return the offset of the first sample line
  /// (as `_parseHeader` in the parser: the first line always belongs to the
  /// header, then every line starting with C or E).
  Future<int> _readHeader() async {
    var size = 64 * 1024;
    while (true) {
      final bytes = await source.read(0, size);
      headerLines.clear();
      var start = 0;
      while (true) {
        final nl = bytes.indexOf(_nl, start);
        if (nl == -1) {
          if (bytes.length < size) {
            // The file ends inside the header.
            if (start < bytes.length) {
              headerLines.add(_line(bytes, start, bytes.length));
            }
            return bytes.length;
          }
          break; // read more
        }
        headerLines.add(_line(bytes, start, nl));
        start = nl + 1;
        if (start >= bytes.length) {
          if (bytes.length < size) return start;
          break;
        }
        final next = bytes[start];
        if (next != _charC && next != _charE) return start;
      }
      size *= 4;
    }
  }

  static String _line(Uint8List bytes, int from, int to) =>
      String.fromCharCodes(bytes, from, to);

  void _startChunk(int offset, int length) {
    final chunk = HsdChunk(
      chunks.length,
      offset,
      length,
      _parser.config.sampleRefIdx,
      configLines.length,
    );
    for (final s in _ports) {
      final clock = s?.clock;
      if (clock == null) continue;
      chunk.ports[s!.info.portIdx] = HsdPortChunkState(
        clock.ordinal,
        clock.lastSampleIdx,
        Float64List.fromList(clock.lastRow),
      );
    }
    chunks.add(chunk);
    _current = chunk;
  }

  void _endChunk(int length) {
    final old = _current!;
    final chunk = HsdChunk(
      old.index,
      old.offset,
      length,
      old.sampleRefIdx,
      old.configVersion,
    )..changesConfig = configLines.length != old.configVersion;
    for (final s in _ports) {
      final clock = s?.clock;
      if (clock == null) continue;
      final p = s!.info.portIdx;
      final state = old.ports[p] ?? HsdPortChunkState(-1, -1, Float64List(0));
      state.length = clock.ordinal - state.ordinal;
      chunk.ports[p] = state;
    }
    chunks[chunk.index] = chunk;
    _current = chunk;
  }

  void _process(HsParseResult result) {
    for (final e in result.events) {
      if (e is HsCorruptSamples) continue;
      if (_headerEvents < headerLines.length &&
          (e is HsConfigCommand || e is HsDeviceErrorEvent)) {
        _headerEvents++;
        continue;
      }
      if (e is HsConfigCommand && _affectsDecoding(e.line)) {
        configLines.add(e.line);
      }
      events.add(e);
    }
  }

  static bool _affectsDecoding(String line) {
    if (line.length < 3 || line.codeUnitAt(0) != _charC) return false;
    final g = line.codeUnitAt(1);
    if (g >= 0x30 && g < 0x30 + numExtensionPorts) return true;
    return line.startsWith('CDF');
  }

  @override
  void sample(
    int portIdx,
    int sampleIdx,
    int sampleRefIdx,
    Float64List scaled,
    int channelCount,
  ) {
    var s = _ports[portIdx];
    if (s == null) {
      final rate = _parser.config.port(portIdx).samplingRate;
      final ref = refRate;
      s = _ports[portIdx] = _PortState(
        HsdPortIndex(
          portIdx: portIdx,
          channelCount: channelCount,
          samplingRate: rate,
          firstSampleRefIdx: sampleRefIdx,
          t0: ref > 0 ? sampleRefIdx / ref : 0,
        ),
        precision,
      );
    }
    final info = s.info;
    if (channelCount != info.channelCount) {
      info.layoutSkipped++;
      return;
    }
    final clock = s.clock;
    if (clock == null) {
      final ref = refRate;
      s.addIrregular(ref > 0 ? sampleRefIdx / ref : 0, scaled);
      return;
    }
    final pyramid = s.pyramid!;
    final step = clock.advance(sampleIdx);
    if (step > 1) {
      final missing = step - 1;
      info.lostCount += missing;
      gaps.add(HsdGap(portIdx, clock.ordinal - missing, missing));
      if (_row.length < channelCount) _row = Float64List(channelCount);
      for (var k = 1; k < step; k++) {
        _interpolate(clock.lastRow, scaled, k, step, _row, channelCount);
        pyramid.add(_row);
      }
    }
    pyramid.add(scaled);
    clock.lastRow.setRange(0, channelCount, scaled);
    info.length = clock.ordinal + 1;
  }

  /// Configuration at the start of [chunk], rebuilt by replaying the header
  /// and the mid-file configuration lines before it.
  HsConfig configFor(HsdChunk chunk) {
    // A cached configuration is only reused for chunks that do not change
    // it; the parser updates its configuration as it reads commands.
    if (!chunk.changesConfig) {
      final cached = _configCache[chunk.configVersion];
      if (cached != null) {
        cached.sampleRefIdx = chunk.sampleRefIdx;
        return cached;
      }
    }
    final config = HsConfig();
    for (final line in headerLines) {
      config.parseCommand(line);
    }
    config.determineSampleRefPortIdx();
    for (var i = 0; i < chunk.configVersion; i++) {
      config.parseCommand(configLines[i]);
    }
    config.device.sampleRefPortIdx = refPortIdx;
    config.sampleRefIdx = chunk.sampleRefIdx;
    if (!chunk.changesConfig) _configCache[chunk.configVersion] = config;
    return config;
  }

  /// Decode the regular-port samples of [chunk] from its [bytes] (the
  /// chunk's byte range of the file).
  @override
  HsdChunkData decodeChunk(HsdChunk chunk, Uint8List bytes) {
    final sink = _ChunkDecoder(chunk, this);
    final parser = HsStreamParser(config: configFor(chunk), sink: sink);
    parser.add(bytes);
    parser.close();
    return sink.result();
  }
}

class _ChunkDecoder implements HsSampleSink {
  final HsdChunk chunk;
  final List<_PortClock?> _clocks = List.filled(numExtensionPorts, null);
  final List<List<List<double>>?> _columns = List.filled(
    numExtensionPorts,
    null,
  );
  final List<int> _channelCount = List.filled(numExtensionPorts, 0);
  Float64List _row = Float64List(64);

  _ChunkDecoder(this.chunk, HsdIndexer indexer) {
    for (var p = 0; p < numExtensionPorts; p++) {
      final state = chunk.ports[p];
      final info = indexer.port(p);
      if (state == null || info == null || !info.regular) continue;
      final n = info.channelCount;
      final clock = _PortClock(
        n,
        ordinal: state.ordinal,
        lastSampleIdx: state.lastSampleIdx,
      );
      if (state.lastRow.length == n) clock.lastRow.setAll(0, state.lastRow);
      _clocks[p] = clock;
      _channelCount[p] = n;
      _columns[p] = [
        for (var c = 0; c < n; c++) indexer.precision.column(state.length),
      ];
    }
  }

  @override
  void sample(
    int portIdx,
    int sampleIdx,
    int sampleRefIdx,
    Float64List scaled,
    int channelCount,
  ) {
    final clock = _clocks[portIdx];
    if (clock == null || channelCount != _channelCount[portIdx]) return;
    final columns = _columns[portIdx]!;
    final first = chunk.ports[portIdx]!.firstOrdinal;
    final step = clock.advance(sampleIdx);
    final end = columns.first.length;
    if (step > 1) {
      if (_row.length < channelCount) _row = Float64List(channelCount);
      for (var k = 1; k < step; k++) {
        final i = clock.ordinal - step + k - first;
        if (i < 0 || i >= end) continue;
        _interpolate(clock.lastRow, scaled, k, step, _row, channelCount);
        for (var c = 0; c < channelCount; c++) {
          columns[c][i] = _row[c];
        }
      }
    }
    final i = clock.ordinal - first;
    if (i >= 0 && i < end) {
      for (var c = 0; c < channelCount; c++) {
        columns[c][i] = scaled[c];
      }
    }
    clock.lastRow.setRange(0, channelCount, scaled);
  }

  HsdChunkData result() => HsdChunkData(chunk.index, [
    for (var p = 0; p < numExtensionPorts; p++)
      _columns[p] == null
          ? null
          : HsdPortColumns(chunk.ports[p]!.firstOrdinal, _columns[p]!),
  ]);
}
