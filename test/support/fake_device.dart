import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:libhyperscanner/libhyperscanner.dart';

/// A channel of a synthetic port: bit width, coding and one-LSB weight.
class FakeChannel {
  final String label;
  final int nBits;
  final int coding;
  final double oneLsb;

  const FakeChannel(
    this.label,
    this.nBits, {
    this.coding = DataCoding.twosComplement,
    this.oneLsb = 1,
  });
}

class FakePort {
  final int portIdx;
  final String dataType;
  final int samplingRate;
  final List<FakeChannel> channels;

  const FakePort(this.portIdx, this.dataType, this.samplingRate, this.channels);

  int get sampleLengthBytes =>
      (8 + channels.fold<int>(0, (s, c) => s + c.nBits)) ~/ 8;

  /// Configuration lines, as sent in reply to `AC`.
  List<String> configLines() => [
    'C${portIdx}I01',
    'C${portIdx}E1',
    'C${portIdx}N${channels.length}',
    'C${portIdx}T$dataType',
    'C${portIdx}R$samplingRate',
    for (var i = 0; i < channels.length; i++)
      'C${portIdx}P$i\t$dataType\t${channels[i].label}\t'
          '${channels[i].nBits}\t${channels[i].coding}\t'
          '${dataType == 'eeg' ? 'uV' : ''}',
    'C${portIdx}W${channels.map((c) => c.oneLsb).join('\t')}',
  ];

  /// Encode one sample: the port character, the sample index and the channel
  /// values packed MSB first, as the device sends it in binary format.
  Uint8List encode(int sampleIdx, List<int> values) {
    final bytes = Uint8List(1 + sampleLengthBytes);
    bytes[0] = 0x30 + portIdx;
    bytes[1] = sampleIdx & 0xFF;
    var bit = 16; // bit position in bytes, MSB first
    for (var c = 0; c < channels.length; c++) {
      final n = channels[c].nBits;
      // Two's complement representation in n bits, without 64-bit shifts.
      var v = values[c];
      if (v < 0) v += _pow2(n);
      for (var b = n - 1; b >= 0; b--) {
        final set = (v ~/ _pow2(b)) % 2 == 1;
        if (set) bytes[bit ~/ 8] |= 0x80 >> (bit % 8);
        bit++;
      }
    }
    return bytes;
  }

  /// The same sample as an ASCII hex line (.hsd body format).
  String encodeAscii(int sampleIdx, List<int> values) {
    final b = encode(sampleIdx, values);
    final hex = StringBuffer(String.fromCharCode(b[0]));
    for (var i = 1; i < b.length; i++) {
      hex.write(b[i].toRadixString(16).toUpperCase().padLeft(2, '0'));
    }
    return '$hex\n';
  }
}

int _pow2(int n) {
  var v = 1;
  for (var i = 0; i < n; i++) {
    v *= 2;
  }
  return v;
}

/// Device configuration lines, as sent in reply to `DC`.
const deviceConfigLines = [
  'CDT02',
  'CDN05F',
  'CDV2.1',
  'CDB4008',
  'CDA0',
  'CDU1',
  'CDF0',
];

/// A standard set of test ports with awkward bit widths.
const testPorts = [
  FakePort(0, 'eeg', 500, [
    FakeChannel('ch1', 24, oneLsb: 0.0670552253),
    FakeChannel('ch2', 24, oneLsb: 0.0670552253),
    FakeChannel('ch3', 12, oneLsb: 0.5),
    FakeChannel('ch4', 12, coding: DataCoding.unsignedInt),
  ]),
  FakePort(7, 'event', 0, [
    FakeChannel('trig_ref', 4, coding: DataCoding.unsignedInt),
    FakeChannel('trig_out', 1, coding: DataCoding.unsignedInt),
    FakeChannel('trig_in0', 1, coding: DataCoding.unsignedInt),
    FakeChannel('trig_in1', 1, coding: DataCoding.unsignedInt),
    FakeChannel('btn', 1, coding: DataCoding.unsignedInt),
  ]),
];

/// An .hsd header for [ports].
String hsdHeader(List<FakePort> ports) => [
  ...deviceConfigLines.where((l) => !l.startsWith('CDF')),
  'CDF1',
  for (final p in ports) ...p.configLines(),
  'CSD20250808',
  'CST231004',
  '',
].join('\n');

/// A scripted Hyperscanner behind a [SerialTransport].
///
/// Replies to the configuration requests of the connection handshake, and
/// sends [samples] (binary frames) once sampling is started.
class FakeHyperscanner implements SerialTransport {
  final List<FakePort> ports;
  final List<Uint8List> samples;

  /// Whether to answer configuration requests at all.
  final bool responsive;

  final _input = StreamController<Uint8List>();
  final List<String> received = [];
  bool closed = false;
  bool sampling = false;

  FakeHyperscanner({
    this.ports = testPorts,
    this.samples = const [],
    this.responsive = true,
  });

  @override
  Stream<Uint8List> get input => _input.stream;

  void _reply(String text) {
    // Deliver asynchronously, in small chunks, as a serial port would.
    final bytes = utf8.encode(text);
    Timer(const Duration(milliseconds: 2), () {
      for (var i = 0; i < bytes.length; i += 7) {
        if (closed) return;
        _input.add(
          Uint8List.fromList(
            bytes.sublist(i, i + 7 > bytes.length ? bytes.length : i + 7),
          ),
        );
      }
    });
  }

  /// Send raw bytes to the host, as if the device sent them.
  void send(List<int> bytes) {
    if (!closed) _input.add(Uint8List.fromList(bytes));
  }

  @override
  Future<void> write(List<int> data) async {
    if (closed) throw const SerialException('closed');
    for (final cmd in ascii.decode(data).split('\n')) {
      if (cmd.isEmpty) continue;
      received.add(cmd);
      if (!responsive) continue;
      switch (cmd) {
        case 'DC':
          _reply('${deviceConfigLines.join('\n')}\n');
        case 'AC':
          _reply('${[for (final p in ports) ...p.configLines()].join('\n')}\n');
        case 'ST':
          _reply('CST231004\n');
        case 'SD':
          _reply('CSD20250808\n');
        case 'AS1':
          sampling = true;
          Timer(const Duration(milliseconds: 2), () {
            // Send all samples in one run of chunks, splitting frames.
            final all = BytesBuilder();
            for (final s in samples) {
              all.add(s);
            }
            final bytes = all.takeBytes();
            for (var i = 0; i < bytes.length; i += 13) {
              send(
                bytes.sublist(i, i + 13 > bytes.length ? bytes.length : i + 13),
              );
            }
          });
        case 'AS0':
          sampling = false;
      }
    }
  }

  /// Simulate unplugging the device.
  Future<void> disconnect() async {
    closed = true;
    await _input.close();
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    await _input.close();
  }
}
