// ignore_for_file: avoid_print

// Command line example for package:libhyperscanner (desktop).
//
//   dart run example/libhyperscanner_example.dart list
//   dart run example/libhyperscanner_example.dart stream [port] [seconds]
//   dart run example/libhyperscanner_example.dart record <out.hsd> [port] [seconds]
//   dart run example/libhyperscanner_example.dart read <file.hsd>

import 'dart:async';
import 'dart:io';

import 'package:libhyperscanner/libhyperscanner.dart';

Future<void> main(List<String> args) async {
  switch (args) {
    case ['list']:
      await listPorts();
    case ['stream', ...final rest]:
      await stream(
        rest.elementAtOrNull(0),
        int.tryParse(rest.elementAtOrNull(1) ?? '') ?? 5,
      );
    case ['record', final out, ...final rest]:
      await stream(
        rest.elementAtOrNull(0),
        int.tryParse(rest.elementAtOrNull(1) ?? '') ?? 5,
        recordTo: out,
      );
    case ['read', final path]:
      await readFile(path);
    default:
      stderr.writeln(
        'usage: list | stream [port] [seconds] | '
        'record <out.hsd> [port] [seconds] | read <file.hsd>',
      );
      exitCode = 64;
  }
}

Future<void> listPorts() async {
  final ports = await SerialPortProvider.platform().listPorts();
  if (ports.isEmpty) print('No USB serial ports found.');
  ports.forEach(print);
}

Future<void> stream(String? portId, int seconds, {String? recordTo}) async {
  final provider = SerialPortProvider.platform();
  final port = portId != null
      ? SerialPortInfo(id: portId)
      : await provider.requestPort(); // first Hyperscanner found
  if (port == null) {
    stderr.writeln('No Hyperscanner found; pass a port, e.g. /dev/ttyACM0');
    exitCode = 1;
    return;
  }

  print('Connecting to ${port.id}...');
  final session = await HyperscannerSession.connect(await provider.open(port));
  printConfig(session.config);

  final counts = <int, int>{};
  session.samples.listen(
    (b) => counts[b.portIdx] = (counts[b.portIdx] ?? 0) + b.length,
  );
  session.events.listen(
    (e) => switch (e) {
      HsConfigCommand() || HsSampleDiscontinuity() => null,
      _ => print(e),
    },
    onError: (Object e) => stderr.writeln('Error: $e'),
  );

  if (recordTo != null) {
    session.startRecording(File(recordTo).openWrite());
    print('Recording to $recordTo');
  }
  await session.startSampling();
  final stopwatch = Stopwatch()..start();
  final timer = Timer.periodic(const Duration(seconds: 1), (_) {
    final secs = stopwatch.elapsedMilliseconds / 1000;
    final rates = [
      for (final MapEntry(key: p, value: n) in counts.entries)
        'port $p: ${(n / secs).toStringAsFixed(1)} Hz',
    ];
    final battery = session.config.device.latestBatteryMillivolts;
    print('${rates.join(', ')}  battery: ${battery ?? '?'} mV');
  });

  await Future.any([
    Future<void>.delayed(Duration(seconds: seconds)),
    session.done,
  ]);
  timer.cancel();
  await session.close();
  print('Done. Corrupt samples: ${session.corruptSampleCount}');
}

Future<void> readFile(String path) async {
  final data = await HsdReader.read(File(path).openRead());
  printConfig(data.config);
  for (final MapEntry(key: p, value: block) in data.ports.entries) {
    final rate = data.config.port(p).samplingRate;
    final duration = rate > 0 ? ' (${block.length / rate} s)' : '';
    print('Port $p: ${block.length} samples$duration');
  }
  print('Corrupt samples: ${data.corruptSampleCount}');
  for (final e in data.config.errorLog) {
    print('Device error at sample ${e.sampleRefIdx}: $e');
  }
}

void printConfig(HsConfig config) {
  final d = config.device;
  print(
    'Hyperscanner #${d.deviceNumber}, type ${d.deviceType}, '
    'firmware ${d.firmwareVersion}',
  );
  for (final port in config.enabledPorts) {
    final labels = port.channels.map((c) => c.label.trim()).join(', ');
    print(
      '  Port ${port.portIdx}: ${port.dataType}, ${port.samplingRate} Hz, '
      '${port.nChannels} channels ($labels)',
    );
  }
}
