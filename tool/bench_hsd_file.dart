// Benchmark indexing and random access of a large .hsd file:
//   dart compile exe tool/bench_hsd_file.dart -o /tmp/bench && /tmp/bench file.hsd
import 'dart:io';
import 'dart:math' as math;

import 'package:libhyperscanner/libhyperscanner.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('usage: bench_hsd_file <file.hsd> [--background]');
    exit(64);
  }
  final background = args.contains('--background');
  final path = args.first;
  final size = File(path).lengthSync();
  final sw = Stopwatch()..start();
  final file = background
      ? await HsdFile.openInBackground(HsByteSourceSpec.path(path))
      : await HsdFile.open(HsByteSource.path(path));
  final firstMs = sw.elapsedMilliseconds;
  final index = await file.indexed;
  final s = sw.elapsedMilliseconds / 1000;
  print('open (first chunk): $firstMs ms');
  print(
    'indexed ${(size / 1e6).toStringAsFixed(0)} MB in ${s.toStringAsFixed(2)} s '
    '= ${(size / 1e6 / s).toStringAsFixed(0)} MB/s',
  );
  print(index);
  for (final p in index.ports.values) {
    print('  $p');
  }
  print(
    '  lost ${index.lostSampleCount}, corrupt ${index.corruptSampleCount}, '
    'events ${index.events.length}',
  );

  final port = index.ports.values.firstWhere((p) => p.regular);
  final channels = [
    for (var c = 0; c < port.channelCount; c++) HsChannelRef(port.portIdx, c),
  ];
  Future<void> timed(String label, Future<Object?> Function() f) async {
    final t = Stopwatch()..start();
    await f();
    print('$label: ${t.elapsedMicroseconds / 1000} ms');
  }

  final d = index.duration;
  await timed(
    'envelope whole file, 2000 bins',
    () => file.envelope(
      HsEnvelopeRequest(channels: channels, t0: 0, t1: d, bins: 2000),
    ),
  );
  final rnd = math.Random(0);
  for (final w in [10.0, 60.0, 600.0]) {
    for (var i = 0; i < 3; i++) {
      final t0 = rnd.nextDouble() * (d - w);
      await timed(
        'envelope ${w}s window at ${t0.toStringAsFixed(0)}s (cold/warm)',
        () => file.envelope(
          HsEnvelopeRequest(channels: channels, t0: t0, t1: t0 + w, bins: 2000),
        ),
      );
    }
  }
  await timed(
    'filtered 10s window (0.5 Hz high-pass, 50 Hz notch, avg ref)',
    () => file.envelope(
      HsEnvelopeRequest(
        channels: channels,
        t0: d / 2,
        t1: d / 2 + 10,
        bins: 2000,
        derived: const HsDerivedSpec(
          highpass: 0.5,
          notch: 50,
          averageReference: true,
        ),
      ),
    ),
  );
  // Scrubbing as a viewer does: a filtered 10 s window of every port at
  // this rate (e.g. a 32-channel EEG group), moved in steps of 1 s.
  final group = [
    for (final p in index.ports.values)
      if (p.samplingRate == port.samplingRate)
        for (var c = 0; c < p.channelCount; c++) HsChannelRef(p.portIdx, c),
  ];
  Future<void> scroll(String label, double from) async {
    final steps = <double>[];
    for (var i = 0; i < 60; i++) {
      final t0 = from + i;
      final t = Stopwatch()..start();
      await file.envelope(
        HsEnvelopeRequest(
          channels: group,
          t0: t0,
          t1: t0 + 10,
          bins: 2000,
          derived: const HsDerivedSpec(highpass: 0.5),
        ),
      );
      steps.add(t.elapsedMicroseconds / 1000);
    }
    steps.sort();
    print(
      'scroll ${group.length} ch filtered 10 s window, 60 x 1 s ($label): '
      'p50 ${steps[30].toStringAsFixed(1)} p90 ${steps[54].toStringAsFixed(1)} '
      'max ${steps.last.toStringAsFixed(1)} ms',
    );
  }

  await scroll('cold', d / 3);
  await scroll('warm', d / 3);

  // The same while the filtered summary of the group is built (as a
  // viewer's overview asks for it): requests are served between its
  // blocks.
  final building = Stopwatch()..start();
  await file.envelope(
    HsEnvelopeRequest(
      channels: group,
      t0: 0,
      t1: d,
      bins: 2000,
      derived: const HsDerivedSpec(highpass: 0.5),
    ),
  );
  final groupBuilt = file.onDerivedProgress.firstWhere((p) => p.done);
  await scroll('while building the summary', d / 2);
  await groupBuilt;
  print(
    'derived summary of ${group.length} ch built in '
    '${building.elapsedMilliseconds} ms',
  );
  final spec = const HsDerivedSpec(highpass: 0.5, notch: 50);
  final built = Stopwatch()..start();
  await file.envelope(
    HsEnvelopeRequest(
      channels: channels,
      t0: 0,
      t1: d,
      bins: 2000,
      derived: spec,
    ),
  );
  await file.onDerivedProgress.firstWhere((p) => p.done);
  print(
    'derived summary of port ${port.portIdx} built in '
    '${built.elapsedMilliseconds} ms',
  );
  await timed(
    'filtered whole file from derived summary',
    () => file.envelope(
      HsEnvelopeRequest(
        channels: channels,
        t0: 0,
        t1: d,
        bins: 2000,
        derived: spec,
      ),
    ),
  );
  print('max RSS ${ProcessInfo.maxRss ~/ (1 << 20)} MB');
  await file.close();
}
