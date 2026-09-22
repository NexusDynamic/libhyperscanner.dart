import 'dart:async';
import 'dart:typed_data';

import 'package:libhyperscanner/libhyperscanner.dart';
import 'package:test/test.dart';

import 'support/fake_device.dart';

const _fast = Duration(milliseconds: 200);
const _quiet = Duration(milliseconds: 20);

Future<HyperscannerSession> connect(FakeHyperscanner device) =>
    HyperscannerSession.connect(
      device,
      responseTimeout: _fast,
      quietPeriod: _quiet,
    );

void main() {
  test('handshake reads the configuration', () async {
    final device = FakeHyperscanner();
    final session = await connect(device);
    addTearDown(session.close);

    expect(device.received, ['AS0', 'DF0', 'DC', 'AC', 'ST', 'SD']);
    final config = session.config;
    expect(config.device.deviceNumber, 0x5F);
    expect(config.device.asciiDataFormat, isFalse);
    expect(config.enabledPorts.map((p) => p.portIdx), [0, 7]);
    expect(config.port(0).channels.map((c) => c.label), [
      'ch1',
      'ch2',
      'ch3',
      'ch4',
    ]);
    expect(config.device.sampleRefPortIdx, 0);
    expect(config.system.date.year, 2025);
  });

  test('streams samples after startSampling', () async {
    final device = FakeHyperscanner(
      samples: [
        for (var i = 0; i < 50; i++) ...[
          testPorts[0].encode(i, [i, -i, i * 10, i]),
          if (i % 10 == 0) testPorts[1].encode(i ~/ 10, [i ~/ 10, 1, 0, 0, 1]),
        ],
      ],
    );
    final session = await connect(device);
    addTearDown(session.close);

    final received = <int, List<SampleBlock>>{};
    session.samples.listen((b) => (received[b.portIdx] ??= []).add(b));
    await session.startSampling();
    expect(device.received.sublist(6), ['SU1', 'AS1']);
    expect(session.isSampling, isTrue);

    await Future<void>.delayed(const Duration(milliseconds: 100));
    final eeg = SampleBlock.concat(received[0]!);
    expect(eeg.length, 50);
    expect(eeg.sampleIdx, [for (var i = 0; i < 50; i++) i]);
    expect(eeg.value(49, 0), 49 * 0.0670552253);
    expect(eeg.value(49, 2), 490 * 0.5);
    final events = SampleBlock.concat(received[7]!);
    expect(events.length, 5);
    expect(events.sampleRefIdx, [1, 11, 21, 31, 41]);
    expect(session.corruptSampleCount, 0);

    await session.stopSampling();
    expect(device.received.sublist(8), ['AS0', 'SU1']);
  });

  test('config updates and device errors arrive as events', () async {
    final device = FakeHyperscanner();
    final session = await connect(device);
    addTearDown(session.close);

    final events = <HsEvent>[];
    session.events.listen(events.add);
    device.send('CDB3850\nE14_AS1\n'.codeUnits);
    await Future<void>.delayed(Duration.zero);

    expect(events, [
      isA<HsConfigCommand>().having((e) => e.line, 'line', 'CDB3850'),
      isA<HsDeviceErrorEvent>()
          .having((e) => e.error.code, 'code', 14)
          .having((e) => e.error.command, 'command', 'AS1'),
    ]);
    expect(session.config.device.latestBatteryMillivolts, 3850);
  });

  test('sendCommand and setTimeDate write commands', () async {
    final device = FakeHyperscanner();
    final session = await connect(device);
    addTearDown(session.close);

    await session.sendCommand('C0G24');
    await session.setTimeDate(DateTime(2026, 9, 22, 8, 5, 3));
    expect(device.received.sublist(6), ['C0G24', 'ST080503', 'SD20260922']);
  });

  test('records to .hsd while streaming', () async {
    final samples = [
      for (var i = 0; i < 20; i++) testPorts[0].encode(i, [i, i, i, i]),
    ];
    final device = FakeHyperscanner(samples: samples);
    final session = await connect(device);
    addTearDown(session.close);

    final sink = StreamController<List<int>>();
    final recorded = sink.stream
        .fold(BytesBuilder(), (b, d) => b..add(d))
        .then((b) => b.takeBytes());
    session.startRecording(sink.sink);
    expect(session.isRecording, isTrue);
    await session.startSampling();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await session.stopRecording();

    final data = HsdReader.readBytes(await recorded);
    expect(data.config.device.deviceNumber, 0x5F);
    expect(data.ports[0]!.sampleIdx, [for (var i = 0; i < 20; i++) i]);
    expect(data.ports[0]!.unscaled, [
      for (var i = 0; i < 20; i++) ...[i, i, i, i],
    ]);
  });

  test('close stops sampling and closes the transport', () async {
    final device = FakeHyperscanner();
    final session = await connect(device);
    await session.startSampling();
    await session.close();
    expect(device.received.last, 'SU1');
    expect(device.received[device.received.length - 2], 'AS0');
    expect(device.closed, isTrue);
    expect(session.isClosed, isTrue);
    await session.done;
    expect(() => session.sendCommand('AS1'), throwsStateError);
  });

  test('a disconnect ends the session', () async {
    final device = FakeHyperscanner();
    final session = await connect(device);
    await device.disconnect();
    await session.done.timeout(const Duration(seconds: 1));
    expect(session.isClosed, isTrue);
  });

  test('connect fails when the device does not answer', () async {
    final device = FakeHyperscanner(responsive: false);
    await expectLater(connect(device), throwsA(isA<HyperscannerException>()));
    expect(device.closed, isTrue);
  });
}
