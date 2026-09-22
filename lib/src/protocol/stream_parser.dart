// Port of the sample reading path of hyperscanner_lib:
//  - StreamFile::open (header parsing, stream_file.cpp)
//  - StreamInterface::read_sample (framing, stream_interface.cpp)
//  - HsSample::parse_sample_raw (decoding, hs_sample.cpp)
//  - hs_read_sample (corrupt counting, recording, hyperscanner.cpp)
//
// The C++ pulls bytes from a blocking stream. This port is push-based: bytes
// are added as they arrive (from a serial port, WebSerial, a USB plugin or a
// file) and complete frames are decoded, so it works on every platform. Where
// the C++ would crash or read out of bounds on malformed input, this port
// counts the sample as corrupt instead; those places are marked "C++:".

import 'dart:convert';
import 'dart:typed_data';

import 'config.dart';
import 'config_defs.dart';
import 'events.dart';
import 'hsd.dart';
import 'sample.dart';

const int _nl = 0x0A;
const int _charC = 0x43;
const int _charE = 0x45;
const int _char0 = 0x30;
const int _char9 = 0x39;

/// Hex digit value of each byte, 0xFF for non-hex characters
/// (`char_hex_to_uint`).
final Uint8List _hexValue = () {
  final t = Uint8List(256)..fillRange(0, 256, 0xFF);
  for (var i = 0; i < 10; i++) {
    t[_char0 + i] = i;
  }
  for (var i = 0; i < 6; i++) {
    t[0x41 + i] = 10 + i;
    t[0x61 + i] = 10 + i;
  }
  return t;
}();

/// 2^n for n = 0..63, computed without shifts (dart2js shifts are 32-bit).
final List<int> _pow2 = () {
  final t = List<int>.filled(64, 1);
  for (var i = 1; i < 64; i++) {
    t[i] = t[i - 1] * 2;
  }
  return t;
}();

/// What [HsStreamParser.add] produced from a chunk of bytes.
class HsParseResult {
  /// Decoded samples, at most one block per port and channel layout.
  final List<SampleBlock> blocks;

  /// Commands, errors, corrupt samples and discontinuities, in stream order.
  final List<HsEvent> events;

  const HsParseResult(this.blocks, this.events);

  bool get isEmpty => blocks.isEmpty && events.isEmpty;
}

/// Receives each decoded sample from an [HsStreamParser] instead of
/// collecting them into [HsParseResult.blocks].
///
/// This avoids building blocks for readers that store samples in their own
/// layout, such as [HsdFile] indexing a large file.
abstract interface class HsSampleSink {
  /// One decoded sample of [portIdx]. [scaled] holds [channelCount] values
  /// in physical units and is reused for the next sample, so copy what you
  /// keep.
  void sample(
    int portIdx,
    int sampleIdx,
    int sampleRefIdx,
    Float64List scaled,
    int channelCount,
  );
}

/// Parses a Hyperscanner byte stream: configuration commands, device errors
/// and samples, in ASCII hex or binary format
/// ([DeviceProperties.asciiDataFormat]).
///
/// Feed bytes with [add] as they arrive; each call returns the samples and
/// events completed by those bytes. One parser holds the state of one stream,
/// so several devices or files can be parsed at the same time.
class HsStreamParser {
  /// Configuration, updated by commands in the stream.
  final HsConfig config;

  bool _inHeader;

  /// Records the stream to an .hsd file while set, see [startRecording].
  HsdWriter? _recorder;

  Uint8List _buf = Uint8List(4096);
  int _start = 0;
  int _end = 0;

  /// Discarding the rest of a malformed line (`skip_line`).
  bool _skipping = false;

  int _corrupt = 0;
  int _corruptSinceLastEvent = 0;
  String _lastCorruptReason = '';

  final List<int> _lastSampleIdx = List<int>.filled(numExtensionPorts, -1);
  final List<SampleBlockBuilder?> _builders = List<SampleBlockBuilder?>.filled(
    numExtensionPorts,
    null,
  );
  final List<SampleBlock> _blocks = [];
  final List<HsEvent> _events = [];

  Float64List _scaled = Float64List(64);
  List<int> _unscaled = List<int>.filled(64, 0);

  /// Decoded sample frame, reused between samples.
  Uint8List _frame = Uint8List(64);

  /// Receives samples instead of [HsParseResult.blocks] when set.
  final HsSampleSink? sink;

  /// A parser for a live device stream, with [config] (usually from the
  /// connection handshake) or an empty configuration.
  ///
  /// With a [sink], samples are passed to it and [HsParseResult.blocks] stays
  /// empty.
  HsStreamParser({HsConfig? config, this.sink})
    : config = config ?? HsConfig(),
      _inHeader = false;

  /// A parser for an .hsd file: the stream starts with a header of
  /// configuration lines (`StreamFile::open`).
  HsStreamParser.hsd({HsConfig? config, this.sink})
    : config = config ?? HsConfig(),
      _inHeader = true;

  /// Whether the .hsd header is still being read.
  bool get inHeader => _inHeader;

  /// Number of malformed samples skipped so far (`hs_corrupt_sample_count`).
  int get corruptSampleCount => _corrupt;

  /// Whether a recording is active.
  bool get isRecording => _recorder != null;

  /// Start recording everything that follows to [writer], beginning with a
  /// header for the current configuration (`hs_stream_to_hsd_file`).
  void startRecording(HsdWriter writer) {
    writer.writeHeader(config);
    _recorder = writer;
  }

  /// Stop recording and return the writer (not closed), or null.
  HsdWriter? stopRecording() {
    final r = _recorder;
    r?.flush();
    _recorder = null;
    return r;
  }

  /// Parse [bytes] and return the samples and events they complete.
  HsParseResult add(List<int> bytes) {
    _append(bytes);
    _parse(endOfStream: false);
    return _takeResult();
  }

  /// Signal the end of the stream: a command without its final newline is
  /// still applied, as in the C++, and an incomplete sample is dropped.
  HsParseResult close() {
    _parse(endOfStream: true);
    _start = _end = 0;
    return _takeResult();
  }

  void _append(List<int> bytes) {
    final n = bytes.length;
    if (n == 0) return;
    if (_end + n > _buf.length) {
      final live = _end - _start;
      if (live + n <= _buf.length && _start > 0) {
        _buf.setRange(0, live, _buf, _start);
      } else {
        var cap = _buf.length * 2;
        while (cap < live + n) {
          cap *= 2;
        }
        _buf = Uint8List(cap)..setRange(0, live, _buf, _start);
      }
      _start = 0;
      _end = live;
    }
    _buf.setRange(_end, _end + n, bytes);
    _end += n;
  }

  HsParseResult _takeResult() {
    for (final b in _builders) {
      if (b != null && !b.isEmpty) _blocks.add(b.take());
    }
    if (_corruptSinceLastEvent > 0) {
      _events.add(
        HsCorruptSamples(_corruptSinceLastEvent, _corrupt, _lastCorruptReason),
      );
      _corruptSinceLastEvent = 0;
    }
    _recorder?.flush();
    if (_blocks.isEmpty && _events.isEmpty) {
      return const HsParseResult([], []);
    }
    final result = HsParseResult(List.of(_blocks), List.of(_events));
    _blocks.clear();
    _events.clear();
    return result;
  }

  int _indexOfNewline(int from) {
    for (var i = from; i < _end; i++) {
      if (_buf[i] == _nl) return i;
    }
    return -1;
  }

  void _markCorrupt(String reason) {
    _corrupt++;
    _corruptSinceLastEvent++;
    _lastCorruptReason = reason;
  }

  void _parse({required bool endOfStream}) {
    if (_inHeader && !_parseHeader(endOfStream)) return;
    while (_parseFrame(endOfStream)) {}
  }

  /// Header lines of an .hsd file (`StreamFile::open`): the header ends at
  /// the first line that does not start with 'C' or 'E'. The first line is
  /// always part of the header. Returns true when the header is done.
  bool _parseHeader(bool endOfStream) {
    while (true) {
      final nl = _indexOfNewline(_start);
      if (nl == -1) {
        if (endOfStream && _start < _end) {
          _applyCommand(_start, _end, record: false);
          _start = _end;
        }
        return false;
      }
      if (nl + 1 >= _end && !endOfStream) return false; // need the next char
      _applyCommand(_start, nl + 1, record: false);
      _start = nl + 1;
      if (_start >= _end) return false;
      final next = _buf[_start];
      if (next != _charC && next != _charE) {
        _inHeader = false;
        config.determineSampleRefPortIdx();
        return true;
      }
    }
  }

  /// Parse one frame (`read_sample` + `hs_read_sample`). Returns false when
  /// more bytes are needed.
  bool _parseFrame(bool endOfStream) {
    if (_skipping) {
      final nl = _indexOfNewline(_start);
      if (nl == -1) {
        _start = _end;
        return false;
      }
      _start = nl + 1;
      _skipping = false;
    }
    if (_start >= _end) return false;

    final first = _buf[_start];

    if (first == _charC || first == _charE) {
      final nl = _indexOfNewline(_start);
      if (nl == -1) {
        // At the end of a file the C++ returns the partial command.
        if (!endOfStream) return false;
        _handleCommandFrame(_start, _end);
        _start = _end;
        return false;
      }
      _handleCommandFrame(_start, nl + 1);
      _start = nl + 1;
      return true;
    }

    // C++: ports 8 and 9 throw out_of_range; treated as invalid here.
    if (first < _char0 ||
        first > _char9 ||
        first - _char0 >= numExtensionPorts) {
      _markCorrupt('Invalid port index character: $first');
      _start++;
      if (first != _nl) _skipping = true;
      return true;
    }

    final portIdx = first - _char0;
    final port = config.extensionPorts[portIdx];
    final ascii = config.device.asciiDataFormat;

    if (!port.boardEnabled) {
      if (ascii) {
        final nl = _indexOfNewline(_start);
        if (nl == -1) {
          if (!endOfStream) return false;
          _start = _end;
        } else {
          _start = nl + 1;
        }
      } else {
        // C++: treated as the end of the stream, since binary samples of
        // unknown length cannot be skipped. Skip one byte and try again.
        _start++;
      }
      _markCorrupt('Sample from disabled port $portIdx');
      return true;
    }

    final len = port.sampleLengthBytes; // sample index + data, in bytes
    if (ascii) {
      final need = 1 + len * 2 + 1; // port char, hex pairs, newline
      if (_end - _start < need) return false;
      if (_frame.length < len + 1) _frame = Uint8List(len + 1);
      final frame = _frame;
      frame[0] = first;
      var h = _start + 1;
      for (var i = 1; i <= len; i++) {
        frame[i] = ((_hexValue[_buf[h]] << 4) | _hexValue[_buf[h + 1]]) & 0xFF;
        h += 2;
      }
      if (_buf[h] != _nl) {
        // A malformed line: two samples run together, or one cut short.
        _markCorrupt('Sample does not end with newline for port $portIdx');
        final consumedEnd = _start + need;
        var nl = -1;
        for (var i = _start + 1; i < consumedEnd; i++) {
          if (_buf[i] == _nl) {
            nl = i;
            break;
          }
        }
        if (nl != -1) {
          _start = nl + 1; // too short: continue with the next line
        } else {
          _start = consumedEnd; // too long: discard the rest of the line
          _skipping = true;
        }
        return true;
      }
      _start += need;
      _handleSampleFrame(frame, len + 1, port);
    } else {
      final need = 1 + len;
      if (_end - _start < need) return false;
      final frame = Uint8List.sublistView(_buf, _start, _start + need);
      _start += need;
      _handleSampleFrame(frame, need, port);
    }
    return true;
  }

  void _applyCommand(int from, int to, {required bool record}) {
    final raw = Uint8List.sublistView(_buf, from, to);
    final line = utf8.decode(raw, allowMalformed: true);
    final error = config.parseCommand(line);
    if (record) _recorder?.writeCommand(raw);
    _events.add(
      error != null
          ? HsDeviceErrorEvent(error)
          : HsConfigCommand(config.lastCommand, config.sampleRefIdx),
    );
  }

  void _handleCommandFrame(int from, int to) {
    // parse_sample_raw rejects frames of 2 bytes or less.
    if (to - from <= 2) {
      _markCorrupt('Sample too short');
      return;
    }
    _applyCommand(from, to, record: true);
  }

  /// Decode one sample (`parse_sample_raw`). The first [frameLength] bytes
  /// of [frame] hold the port index character, the sample index and the
  /// channel data.
  void _handleSampleFrame(
    Uint8List frame,
    int frameLength,
    ExtensionPort port,
  ) {
    if (frameLength <= 2) {
      _markCorrupt('Sample too short');
      return;
    }
    final portIdx = port.portIdx;
    final sampleIdx = frame[1];

    // If this is the reference port, increment the global sample_ref_idx.
    // As in the C++, this happens even if decoding fails below.
    if (portIdx == config.device.sampleRefPortIdx) config.sampleRefIdx++;
    final sampleRefIdx = config.sampleRefIdx;

    final nChannels = port.nChannels;
    if (port.channels.length < nChannels) {
      _markCorrupt('Port $portIdx channels not configured'); // C++: UB
      return;
    }
    if (_scaled.length < nChannels) {
      _scaled = Float64List(nChannels);
      _unscaled = List<int>.filled(nChannels, 0);
    }

    final sampleLengthBytes = port.sampleLengthBytes;
    var maxBits = 0;
    var iByte = 2; // first byte after the sample index
    var bitPos = 7;
    for (var ch = 0; ch < nChannels; ch++) {
      final props = port.channels[ch];
      final nBits = props.nBits;
      if (nBits > 53) {
        // C++: int64 arithmetic, which cannot be exact on the web.
        _markCorrupt('Channel $ch of port $portIdx has more than 53 bits');
        return;
      }
      if (nBits > maxBits) maxBits = nBits;
      var raw = 0;
      var bitsLeft = nBits;

      // Arithmetic instead of shifts on raw, so values up to 53 bits are
      // exact on the web too.
      while (bitsLeft > 0 && iByte < sampleLengthBytes + 2) {
        // C++: reads past the end of the sample if the channel bits do not
        // fill whole bytes; missing bytes read as 0 here.
        final byte = iByte < frameLength ? frame[iByte] : 0;
        if (bitsLeft > 8 && bitPos == 7) {
          // A whole byte
          raw = raw * 256 + byte;
          bitsLeft -= 8;
          iByte++;
        } else if (bitsLeft > bitPos) {
          // The remaining bits of this byte
          raw = raw * _pow2[bitPos + 1] + (byte & ((1 << (bitPos + 1)) - 1));
          bitsLeft -= bitPos + 1;
          iByte++;
          bitPos = 7;
        } else {
          // Only the required bits of this byte
          raw =
              raw * _pow2[bitsLeft] +
              ((byte >> (bitPos + 1 - bitsLeft)) & ((1 << bitsLeft) - 1));
          bitPos -= bitsLeft;
          bitsLeft = 0;
        }
      }

      switch (props.coding) {
        case DataCoding.unsignedInt:
          break;
        case DataCoding.twosComplement:
          if (nBits > 0 && raw >= _pow2[nBits - 1]) raw -= _pow2[nBits];
        default:
          _markCorrupt(
            'Unknown coding ${props.coding} for port $portIdx, '
            'channel $ch',
          );
          return;
      }
      _unscaled[ch] = raw;
      _scaled[ch] = raw.toDouble() * props.oneLsb;
    }

    _recorder?.writeSample(frame, frameLength);

    final last = _lastSampleIdx[portIdx];
    if (last != -1 && sampleIdx != (last + 1) % 256) {
      _events.add(
        HsSampleDiscontinuity(portIdx, last, sampleIdx, sampleRefIdx),
      );
    }
    _lastSampleIdx[portIdx] = sampleIdx;

    final sink = this.sink;
    if (sink != null) {
      sink.sample(portIdx, sampleIdx, sampleRefIdx, _scaled, nChannels);
      return;
    }

    var builder = _builders[portIdx];
    // Unsigned 32-bit values do not fit an Int32List.
    final int32 = maxBits < 32;
    if (builder == null ||
        builder.channelCount != nChannels ||
        builder.int32 != int32) {
      if (builder != null && !builder.isEmpty) _blocks.add(builder.take());
      builder = _builders[portIdx] = SampleBlockBuilder(
        portIdx,
        nChannels,
        int32: int32,
      );
    }
    builder.add(sampleIdx, sampleRefIdx, _scaled, _unscaled);
  }
}
