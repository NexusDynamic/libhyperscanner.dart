import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:libhyperscanner/libhyperscanner.dart';
import 'package:test/test.dart';

import 'support/fake_device.dart';

/// Values of the test ports: 24-bit extremes, 12-bit, and event bits.
final eegValues = [
  [8388607, -8388608, 2047, 4095],
  [-1, 1, -2048, 0],
  [-4515266, 1261558, -197, 3000],
];
final eventValues = [
  [15, 1, 0, 1, 0],
  [0, 0, 1, 0, 1],
];

HsConfig liveConfig() {
  final c = HsConfig();
  for (final line in [
    ...deviceConfigLines,
    for (final p in testPorts) ...p.configLines(),
  ]) {
    c.parseCommand(line);
  }
  c.determineSampleRefPortIdx();
  return c;
}

/// Samples of both test ports, interleaved.
List<Uint8List> binarySamples() => [
  testPorts[0].encode(0, eegValues[0]),
  testPorts[1].encode(0, eventValues[0]),
  testPorts[0].encode(1, eegValues[1]),
  testPorts[0].encode(2, eegValues[2]),
  testPorts[1].encode(1, eventValues[1]),
];

String asciiBody() => [
  testPorts[0].encodeAscii(0, eegValues[0]),
  testPorts[1].encodeAscii(0, eventValues[0]),
  testPorts[0].encodeAscii(1, eegValues[1]),
  testPorts[0].encodeAscii(2, eegValues[2]),
  testPorts[1].encodeAscii(1, eventValues[1]),
].join();

List<int> flatten(List<List<int>> rows) => [for (final r in rows) ...r];

/// Collects all results of a parser into one block per port.
class Collected {
  final Map<int, SampleBlock> ports = {};
  final List<HsEvent> events = [];

  void add(HsParseResult r) {
    for (final b in r.blocks) {
      final prev = ports[b.portIdx];
      ports[b.portIdx] = prev == null ? b : SampleBlock.concat([prev, b]);
    }
    events.addAll(r.events);
  }
}

void main() {
  group('binary format', () {
    test('decodes samples of any bit width', () {
      final parser = HsStreamParser(config: liveConfig());
      final out = Collected()
        ..add(parser.add([for (final s in binarySamples()) ...s]));

      final eeg = out.ports[0]!;
      expect(eeg.length, 3);
      expect(eeg.channelCount, 4);
      expect(eeg.sampleIdx, [0, 1, 2]);
      expect(eeg.unscaled, flatten(eegValues));
      expect(eeg.value(0, 0), 8388607 * 0.0670552253);
      expect(eeg.value(1, 2), -2048 * 0.5);
      expect(eeg.row(2)[3], 3000);
      expect(eeg.channel(0), [for (final r in eegValues) r[0] * 0.0670552253]);

      final events = out.ports[7]!;
      expect(events.unscaled, flatten(eventValues));
      expect(parser.corruptSampleCount, 0);
    });

    test('byte-by-byte input gives the same result', () {
      final whole = Collected()
        ..add(
          HsStreamParser(
            config: liveConfig(),
          ).add([for (final s in binarySamples()) ...s]),
        );
      final parser = HsStreamParser(config: liveConfig());
      final split = Collected();
      for (final byte in [for (final s in binarySamples()) ...s]) {
        split.add(parser.add([byte]));
      }
      for (final port in [0, 7]) {
        expect(split.ports[port]!.unscaled, whole.ports[port]!.unscaled);
        expect(
          split.ports[port]!.sampleRefIdx,
          whole.ports[port]!.sampleRefIdx,
        );
      }
    });

    test('reference index counts samples of the reference port', () {
      final out = Collected()
        ..add(
          HsStreamParser(
            config: liveConfig(),
          ).add([for (final s in binarySamples()) ...s]),
        );
      expect(out.ports[0]!.sampleRefIdx, [1, 2, 3]);
      expect(out.ports[7]!.sampleRefIdx, [1, 3]);
    });

    test('commands between samples update the config', () {
      final parser = HsStreamParser(config: liveConfig());
      final out = Collected()
        ..add(
          parser.add([
            ...testPorts[0].encode(0, eegValues[0]),
            ...utf8.encode('CDB3900\n'),
            ...utf8.encode('E1_000000012\n'),
            ...testPorts[0].encode(1, eegValues[1]),
          ]),
        );
      expect(out.ports[0]!.length, 2);
      expect(parser.config.device.latestBatteryMillivolts, 3900);
      expect(out.events, [
        isA<HsConfigCommand>().having((e) => e.line, 'line', 'CDB3900'),
        isA<HsDeviceErrorEvent>().having((e) => e.error.code, 'code', 1),
      ]);
    });

    test('sample index gaps are reported', () {
      final parser = HsStreamParser(config: liveConfig());
      final out = Collected()
        ..add(
          parser.add([
            ...testPorts[0].encode(254, eegValues[0]),
            ...testPorts[0].encode(255, eegValues[0]),
            ...testPorts[0].encode(0, eegValues[0]),
            ...testPorts[0].encode(5, eegValues[0]),
          ]),
        );
      final gap = out.events.whereType<HsSampleDiscontinuity>().single;
      expect(gap.portIdx, 0);
      expect(gap.previousSampleIdx, 0);
      expect(gap.sampleIdx, 5);
      expect(gap.missing, 4);
    });

    test('unsigned 32-bit channels keep their full range', () {
      const port = FakePort(1, 'aux', 100, [
        FakeChannel('big', 32, coding: DataCoding.unsignedInt),
        FakeChannel('neg', 32),
      ]);
      final config = HsConfig();
      port.configLines().forEach(config.parseCommand);
      final out = Collected()
        ..add(
          HsStreamParser(
            config: config,
          ).add(port.encode(0, [4294967295, -2147483648])),
        );
      expect(out.ports[1]!.unscaled, [4294967295, -2147483648]);
    });
  });

  group('ASCII format (.hsd)', () {
    String hsd() => hsdHeader(testPorts) + asciiBody();

    test('reads header and samples', () {
      final data = HsdReader.readBytes(utf8.encode(hsd()));
      expect(data.config.device.asciiDataFormat, isTrue);
      expect(data.config.device.sampleRefPortIdx, 0);
      expect(data.config.system.date.year, 2025);
      expect(data.ports[0]!.unscaled, flatten(eegValues));
      expect(data.ports[7]!.unscaled, flatten(eventValues));
      expect(data.corruptSampleCount, 0);
    });

    test('streamed input in odd chunks gives the same result', () async {
      final bytes = utf8.encode(hsd());
      final chunks = [
        for (var i = 0; i < bytes.length; i += 5)
          bytes.sublist(i, i + 5 > bytes.length ? bytes.length : i + 5),
      ];
      final data = await HsdReader.read(Stream.fromIterable(chunks));
      expect(data.ports[0]!.unscaled, flatten(eegValues));
      expect(data.ports[7]!.unscaled, flatten(eventValues));
    });

    test('malformed lines are skipped and counted', () {
      final good = testPorts[0].encodeAscii(3, eegValues[0]);
      final body = [
        testPorts[0].encodeAscii(0, eegValues[0]),
        good.substring(0, 9), // cut short: resync on its newline
        '\n',
        testPorts[0].encodeAscii(1, eegValues[1]),
        good.trimRight() + good, // two run together: skip the rest
        'X garbage\n', // invalid port character
        '3AABB\n', // disabled port
        testPorts[0].encodeAscii(2, eegValues[2]),
      ].join();
      final data = HsdReader.readBytes(
        utf8.encode(hsdHeader(testPorts) + body),
      );
      expect(data.ports[0]!.sampleIdx, [0, 1, 2]);
      expect(data.ports[0]!.unscaled, flatten(eegValues));
      expect(data.corruptSampleCount, 4);
    });

    test('a final command without newline is still applied', () {
      final data = HsdReader.readBytes(utf8.encode('${hsd()}CDB3777'));
      expect(data.config.device.latestBatteryMillivolts, 3777);
    });

    test('a header-only file has no samples', () {
      final data = HsdReader.readBytes(utf8.encode(hsdHeader(testPorts)));
      expect(data.ports, isEmpty);
      expect(data.config.port(0).nChannels, 4);
    });
  });

  group('recording', () {
    test('round-trips through HsdWriter', () async {
      final parser = HsStreamParser(config: liveConfig());
      final sink = _BytesSink();
      final writer = HsdWriter(sink);
      final header = parser.config.commandHistory;
      parser.startRecording(writer);
      final live = Collected()
        ..add(
          parser.add([
            ...binarySamples()[0],
            ...utf8.encode('CDB3900\n'),
            for (final s in binarySamples().skip(1)) ...s,
          ]),
        );
      parser.stopRecording();
      await writer.close();

      final text = utf8.decode(sink.bytes);
      expect(text, startsWith('${header}CDF1\n'));
      expect(text, contains('CDB3900\n'));

      final replay = HsdReader.readBytes(sink.bytes);
      expect(replay.corruptSampleCount, 0);
      for (final port in [0, 7]) {
        expect(replay.ports[port]!.unscaled, live.ports[port]!.unscaled);
        expect(
          replay.ports[port]!.sampleRefIdx,
          live.ports[port]!.sampleRefIdx,
        );
      }
      expect(replay.config.device.latestBatteryMillivolts, 3900);
    });
  });
}

class _BytesSink implements StreamSink<List<int>> {
  final _builder = BytesBuilder();
  final _done = Completer<void>();

  Uint8List get bytes => _builder.toBytes();

  @override
  void add(List<int> data) => _builder.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.forEach(add);

  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<void> get done => _done.future;
}
