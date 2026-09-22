import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'config.dart';
import 'events.dart';
import 'sample.dart';
import 'stream_parser.dart';

const _hex = [
  0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, //
  0x38, 0x39, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46,
];

/// Writes an .hsd recording (`hs_stream_to_hsd_file` and `to_hsd_string` in
/// the C++ library).
///
/// The file starts with the configuration command history, followed by
/// `CDF1` (recordings are always ASCII hex), then one line per sample
/// (`<port><hex bytes>\n`) and any commands received while recording.
class HsdWriter {
  final StreamSink<List<int>> _sink;
  final BytesBuilder _pending = BytesBuilder(copy: false);
  final Uint8List _line = Uint8List(2048);
  bool _closed = false;

  HsdWriter(this._sink);

  /// Write the header for [config]. Call once, before any samples.
  void writeHeader(HsConfig config) {
    _pending
      ..add(utf8.encode(config.commandHistory))
      ..add(const [0x43, 0x44, 0x46, 0x31, 0x0A]); // CDF1\n
  }

  /// Write a command line exactly as received (including its newline).
  void writeCommand(List<int> raw) => _pending.add(Uint8List.fromList(raw));

  /// Write a sample frame: the port index character followed by the raw
  /// sample bytes (sample index and data).
  void writeSample(Uint8List frame, [int length = -1]) {
    if (length < 0) length = frame.length;
    final size = 1 + (length - 1) * 2 + 1;
    final out = size <= _line.length ? _line : Uint8List(size);
    out[0] = frame[0];
    var j = 1;
    for (var i = 1; i < length; i++) {
      out[j++] = _hex[frame[i] >> 4];
      out[j++] = _hex[frame[i] & 0x0F];
    }
    out[j++] = 0x0A;
    _pending.add(Uint8List.fromList(Uint8List.sublistView(out, 0, j)));
  }

  /// Pass buffered output to the sink.
  void flush() {
    if (_closed || _pending.isEmpty) return;
    _sink.add(_pending.takeBytes());
  }

  /// Flush and close the sink.
  Future<void> close() async {
    if (_closed) return;
    flush();
    _closed = true;
    await _sink.close();
  }
}

/// Everything in an .hsd file, decoded.
class HsdData {
  final HsConfig config;

  /// Samples per port, for ports that had any.
  final Map<int, SampleBlock> ports;

  /// Commands, device errors and discontinuities found after the header.
  final List<HsEvent> events;

  /// Number of malformed samples skipped.
  final int corruptSampleCount;

  const HsdData(this.config, this.ports, this.events, this.corruptSampleCount);
}

/// Reads .hsd files (`hs_stream_file_init` and the read loop of the C++
/// library). Works on all platforms: pass bytes from a file picker on the
/// web, or a `File.openRead()` stream on native platforms.
abstract final class HsdReader {
  /// Decode a whole .hsd file held in memory.
  static HsdData readBytes(List<int> bytes) {
    final parser = HsStreamParser.hsd();
    final results = [parser.add(bytes), parser.close()];
    return _collect(parser, results);
  }

  /// Decode an .hsd file from a byte stream, all at once.
  static Future<HsdData> read(Stream<List<int>> bytes) async {
    final parser = HsStreamParser.hsd();
    final results = <HsParseResult>[];
    await for (final chunk in bytes) {
      results.add(parser.add(chunk));
    }
    results.add(parser.close());
    return _collect(parser, results);
  }

  /// Decode an .hsd file incrementally, e.g. to show a large file while it
  /// loads. The parser's config is complete once the first result arrives.
  static Stream<HsParseResult> readIncremental(
    Stream<List<int>> bytes, {
    HsStreamParser? parser,
  }) async* {
    parser ??= HsStreamParser.hsd();
    await for (final chunk in bytes) {
      final result = parser.add(chunk);
      if (!result.isEmpty) yield result;
    }
    final result = parser.close();
    if (!result.isEmpty) yield result;
  }

  static HsdData _collect(HsStreamParser parser, List<HsParseResult> results) {
    final byPort = <int, List<SampleBlock>>{};
    final events = <HsEvent>[];
    for (final r in results) {
      for (final b in r.blocks) {
        (byPort[b.portIdx] ??= []).add(b);
      }
      events.addAll(r.events.where((e) => e is! HsCorruptSamples));
    }
    final ports = <int, SampleBlock>{};
    for (final e in byPort.entries) {
      // A port's channel count only changes if the config does mid-file;
      // keep the blocks matching the latest layout.
      final last = e.value.last;
      final same = e.value.where((b) => b.channelCount == last.channelCount);
      ports[e.key] = SampleBlock.concat(same.toList());
    }
    return HsdData(parser.config, ports, events, parser.corruptSampleCount);
  }
}
