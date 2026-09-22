import 'package:libhyperscanner/libhyperscanner.dart';
import 'package:test/test.dart';

import 'support/fake_device.dart';

HsConfig configFor(List<String> lines) {
  final config = HsConfig();
  for (final line in lines) {
    config.parseCommand('$line\n');
  }
  return config;
}

void main() {
  group('device commands', () {
    test('are parsed', () {
      final c = configFor([
        ...deviceConfigLines,
        'CDH3299',
        'CDWL3498',
        'CDWH3699',
        'CDE1',
      ]);
      final d = c.device;
      expect(d.deviceType, 2);
      expect(d.deviceNumber, 0x5F);
      expect(d.firmwareVersion, '2.1');
      expect(d.latestBatteryMillivolts, 4008);
      expect(d.autoStartSdCardLogging, isFalse);
      expect(d.usbEnabled, isTrue);
      expect(d.asciiDataFormat, isFalse);
      expect(d.powerBatteryShutdownThd, 3299);
      expect(d.powerBatteryLowBattLowThd, 3498);
      expect(d.powerBatteryLowBattHighThd, 3699);
      expect(d.dataAesEncryption, isTrue);
    });

    test('battery reports are logged with the reference sample index', () {
      final c = configFor(['CDB4008']);
      c.sampleRefIdx = 1234;
      c.parseCommand('CDB4000\r\n');
      expect(
        c.device.batteryVoltage.map((b) => (b.sampleRefIdx, b.millivolts)),
        [(0, 4008), (1234, 4000)],
      );
    });

    test('numbers are parsed like std::stoi', () {
      final c = configFor(['CDH 42abc', 'CDN0x1F', 'CDTzz']);
      expect(c.device.powerBatteryShutdownThd, 42);
      expect(c.device.deviceNumber, 0x1F);
      expect(c.device.deviceType, -1); // invalid, unchanged
    });
  });

  group('system commands', () {
    test('time and date', () {
      final c = configFor(['CST231004', 'CSD20250808']);
      expect(c.system.time.hour, 23);
      expect(c.system.time.minute, 10);
      expect(c.system.time.second, 4);
      expect(c.system.date.year, 2025);
      expect(c.system.date.month, 8);
      expect(c.system.date.day, 8);
    });

    test('malformed time is ignored', () {
      final c = configFor(['CST2310']);
      expect(c.system.time.hour, 0);
    });
  });

  group('port commands', () {
    late HsConfig c;
    setUp(() => c = configFor([for (final p in testPorts) ...p.configLines()]));

    test('port properties', () {
      final p = c.port(0);
      expect(p.boardId, 1);
      expect(p.boardEnabled, isTrue);
      expect(p.nChannels, 4);
      expect(p.dataType, 'eeg');
      expect(p.samplingRate, 500);
      expect(c.port(1).boardEnabled, isFalse);
      expect(c.enabledPorts.map((p) => p.portIdx), [0, 7]);
    });

    test('channel properties and weights', () {
      final ch = c.port(0).channels;
      expect(ch.map((c) => c.label), ['ch1', 'ch2', 'ch3', 'ch4']);
      expect(ch.map((c) => c.nBits), [24, 24, 12, 12]);
      expect(ch.map((c) => c.sigFig), [8, 8, 4, 4]);
      expect(ch.map((c) => c.coding), [1, 1, 1, 0]);
      expect(ch.map((c) => c.unit), everyElement('uV'));
      expect(ch.map((c) => c.oneLsb), [0.0670552253, 0.0670552253, 0.5, 1]);
      expect(c.port(7).channels.first.unit, '');
    });

    test('sample length', () {
      expect(c.port(0).sampleLengthBits, 80);
      expect(c.port(0).sampleLengthBytes, 10);
      expect(c.port(7).sampleLengthBytes, 2);
      expect(c.port(3).sampleLengthBits, 0);
    });

    test('unknown commands are kept', () {
      c.sampleRefIdx = 7;
      c.parseCommand('C0G24\n');
      expect(c.port(0).unparsedCommands.single.command, 'C0G24');
      expect(c.port(0).unparsedCommands.single.sampleRefIdx, 7);
    });

    test('reference port prefers EEG at the highest rate', () {
      expect(c.determineSampleRefPortIdx(), isTrue);
      expect(c.device.sampleRefPortIdx, 0);
      c.parseCommand('C7R1000');
      c.determineSampleRefPortIdx();
      expect(c.device.sampleRefPortIdx, 7);
      expect(HsConfig().determineSampleRefPortIdx(), isFalse);
    });
  });

  group('errors', () {
    test('are logged with their description', () {
      final c = HsConfig()..sampleRefIdx = 99;
      final e = c.parseCommand('E2_5\n');
      expect(e, isNotNull);
      expect(e!.code, 2);
      expect(e.command, '5');
      expect(e.sampleRefIdx, 99);
      expect(e.description, startsWith('Bus comm. error'));
      expect(c.errorLog, [e]);
    });

    test('unknown codes do not throw', () {
      final c = HsConfig();
      expect(c.parseCommand('E77_x')!.description, contains('Unknown'));
      expect(c.parseCommand('Exx_x'), isNull);
    });
  });

  test('command history skips status commands', () {
    final c = configFor(['CDT02', 'CDF1', 'C0S1', 'CSU1', 'E10_C6R200', 'C0']);
    expect(c.commandHistory, 'CDT02\nE10_C6R200\n');
    expect(c.lastCommand, 'E10_C6R200');
  });

  test('toJson has the C++ structure', () {
    final c = configFor([
      ...deviceConfigLines,
      for (final p in testPorts) ...p.configLines(),
    ]);
    final json = c.toJson();
    expect(json.keys, [
      'system_properties',
      'device_properties',
      'extension_ports',
      'error_log',
    ]);
    final device = json['device_properties'] as Map;
    expect(device['device_type'], '2');
    final ports = json['extension_ports'] as List;
    expect(ports, hasLength(8));
    final ch = ((ports[0] as Map)['channels'] as List).first as Map;
    expect(ch['coding'], '1');
    expect(ch['one_LSB'], 0.0670552253);
  });

  test('clear resets everything', () {
    final c = configFor([...deviceConfigLines, ...testPorts[0].configLines()])
      ..clear();
    expect(c.toJson(), HsConfig().toJson());
    expect(c.commandHistory, isEmpty);
  });
}
