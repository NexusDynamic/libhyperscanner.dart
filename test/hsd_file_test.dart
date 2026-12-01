@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:libhyperscanner/libhyperscanner.dart';
import 'package:test/test.dart';

const _vendor = 'src/vendor/hyperscanner_lib';
const _fixtures = {
  'corrupt_test_file.hsd': '$_vendor/source_lib/corrupt_test_file.hsd',
  'small.hsd': '$_vendor/tools/python_mne_loadhsd/src/load_hsd/tests/small.hsd',
  'small3.hsd':
      '$_vendor/tools/python_mne_loadhsd/src/load_hsd/tests/small3.hsd',
};

/// Samples of a regular port on its unwrapped counter, with lost samples
/// linearly interpolated: an independent version of the viewer's
/// `PortClock`, for comparison.
List<Float64List> expectedColumns(SampleBlock b) {
  final ordinals = <int>[];
  var n = -1;
  for (var i = 0; i < b.length; i++) {
    var step = 1;
    if (i > 0) {
      step = (b.sampleIdx[i] - b.sampleIdx[i - 1]) % 256;
      if (step == 0) step = 256;
    }
    n += step;
    ordinals.add(n);
  }
  final len = n + 1;
  return [
    for (var c = 0; c < b.channelCount; c++)
      () {
        final out = Float64List(len);
        for (var i = 0; i < b.length; i++) {
          final o = ordinals[i];
          out[o] = b.value(i, c);
          if (i > 0) {
            final p = ordinals[i - 1];
            for (var k = p + 1; k < o; k++) {
              final f = (k - p) / (o - p);
              out[k] =
                  b.value(i - 1, c) + (b.value(i, c) - b.value(i - 1, c)) * f;
            }
          }
        }
        return out;
      }(),
  ];
}

/// A skip reason when the hyperscanner_lib submodule (on gitlab.au.dk, not
/// reachable from the GitHub mirror's CI) has not been checked out.
Object _needs(String path) =>
    File(path).existsSync() ? false : 'hyperscanner_lib submodule missing';

void main() {
  test('32-bit samples only when asked for', () async {
    final path = _fixtures['small.hsd']!;
    final hsd = await HsdFile.open(
      HsByteSource.path(path),
      options: const HsdFileOptions(precision: SamplePrecision.compact),
    );
    final index = await hsd.indexed;
    final info = index.ports.values.firstWhere((p) => p.regular);
    final w = await hsd.read(
      HsReadRequest(
        channels: [HsChannelRef(info.portIdx, 0)],
        t0: info.t0,
        t1: info.t1,
      ),
    );
    expect(w.channels.single, isA<Float32List>());
    await hsd.close();
  }, skip: _needs(_fixtures['small.hsd']!));

  for (final MapEntry(key: name, value: path) in _fixtures.entries) {
    final file = File(path);
    group(name, () {
      late HsdData reference;
      late HsdFile hsd;

      setUpAll(() async {
        reference = HsdReader.readBytes(file.readAsBytesSync());
        // Small chunks, so every file spans many of them.
        hsd = await HsdFile.open(
          HsByteSource.path(path),
          options: const HsdFileOptions(chunkBytes: 4096, cacheBytes: 1 << 16),
        );
        await hsd.indexed;
      });
      tearDownAll(() => hsd.close());

      test('index matches HsdReader', () {
        final index = hsd.index;
        expect(index.complete, isTrue);
        expect(index.corruptSampleCount, reference.corruptSampleCount);
        // Commands and errors after the header, as HsdReader reports them.
        bool mid(HsEvent e) => e is HsConfigCommand || e is HsDeviceErrorEvent;
        final header =
            reference.events.where(mid).length - index.events.where(mid).length;
        expect(header, greaterThan(0), reason: 'header lines are left out');
        expect(
          index.events.where(mid).map((e) => e.toString()),
          reference.events.where(mid).skip(header).map((e) => e.toString()),
        );
        expect(index.refPortIdx, reference.config.device.sampleRefPortIdx);
        expect(index.ports.keys.toSet(), reference.ports.keys.toSet());
        for (final MapEntry(key: p, value: block) in reference.ports.entries) {
          final info = index.ports[p]!;
          expect(info.channelCount, block.channelCount);
          if (info.regular) {
            final expected = expectedColumns(block);
            expect(info.length, expected.first.length, reason: 'port $p');
            expect(info.length - info.lostCount, block.length);
          } else {
            final irregular = index.irregular[p]!;
            expect(irregular.length, block.length);
            for (var i = 0; i < block.length; i++) {
              expect(
                irregular.times[i],
                closeTo(block.sampleRefIdx[i] / index.refRate, 1e-12),
              );
              for (var c = 0; c < block.channelCount; c++) {
                expect(irregular.channels[c][i], block.value(i, c));
              }
            }
          }
        }
      });

      test('reading each port gives every sample', () async {
        final index = hsd.index;
        for (final MapEntry(key: p, value: block) in reference.ports.entries) {
          final info = index.ports[p]!;
          if (!info.regular) continue;
          final expected = expectedColumns(block);
          final window = await hsd.read(
            HsReadRequest(
              channels: [
                for (var c = 0; c < info.channelCount; c++) HsChannelRef(p, c),
              ],
              t0: info.t0,
              t1: info.t1,
            ),
          );
          expect(window.length, info.length, reason: 'port $p');
          // As decoded, not reduced to 32-bit floats.
          expect(window.channels.first, isA<Float64List>());
          String? mismatch;
          for (var c = 0; c < info.channelCount && mismatch == null; c++) {
            for (var i = 0; i < info.length; i++) {
              final e = expected[c][i];
              final v = window.channels[c][i];
              if ((v - e).abs() > e.abs() * 1e-12 + 1e-12) {
                mismatch = 'port $p channel $c sample $i: $v != $e';
                break;
              }
            }
          }
          expect(mismatch, isNull);
        }
      });

      test('envelopes bound the samples in each bin', () async {
        final index = hsd.index;
        for (final info in index.ports.values.where((p) => p.regular)) {
          final channels = [
            for (var c = 0; c < info.channelCount; c++)
              HsChannelRef(info.portIdx, c),
          ];
          final all = await hsd.read(
            HsReadRequest(channels: channels, t0: info.t0, t1: info.t1),
          );
          for (final bins in [3, 17, 200, info.length ~/ 3]) {
            if (bins < 1) continue;
            final env = await hsd.envelope(
              HsEnvelopeRequest(
                channels: channels,
                t0: info.t0,
                t1: info.t1,
                bins: bins,
              ),
            );
            if (env.samples) continue;
            String? outside;
            for (var c = 0; c < channels.length && outside == null; c++) {
              for (var i = 0; i < all.length; i++) {
                final t = all.start + i / all.samplingRate;
                final pos = (t - env.start) / env.step;
                // Either side of a bin edge is fine.
                if ((pos - pos.round()).abs() < 1e-6) continue;
                final b = pos.floor();
                if (b < 0 || b >= bins) continue;
                // Envelopes are 32-bit (drawn); the samples are exact.
                final v = (Float32List(1)..[0] = all.channels[c][i])[0];
                if (!(env.min[c][b] <= v && env.max[c][b] >= v)) {
                  outside =
                      'bins $bins channel $c sample $i ($v) outside '
                      '[${env.min[c][b]}, ${env.max[c][b]}] of bin $b';
                  break;
                }
              }
              expect(env.stats[c].count, greaterThan(0));
            }
            expect(outside, isNull, reason: 'port ${info.portIdx}');
          }
        }
      });
    }, skip: _needs(path));
  }

  group('derived views of small3.hsd', () {
    final path = _fixtures['small3.hsd']!;
    late HsdFile hsd;
    late HsdPortIndex info;
    late List<HsChannelRef> channels;
    const spec = HsDerivedSpec(
      highpass: 1,
      notch: 50,
      averageReference: true,
      exclude: {2},
      meanOf: [0, 1, 3],
    );

    setUpAll(() async {
      hsd = await HsdFile.open(
        HsByteSource.path(path),
        options: const HsdFileOptions(chunkBytes: 16384),
      );
      final index = await hsd.indexed;
      info = index.ports.values.firstWhere(
        (p) => p.regular && p.channelCount == 8,
      );
      channels = [
        for (var c = 0; c < info.channelCount; c++)
          HsChannelRef(info.portIdx, c),
      ];
    });
    tearDownAll(() => hsd.close());

    test(
      'the block-built summary matches filtering the whole signal',
      () async {
        // Filtered in one piece, as the Python viewer does.
        final whole = await hsd.read(
          HsReadRequest(
            channels: channels,
            t0: info.t0,
            t1: info.t1,
            derived: spec,
          ),
        );
        expect(whole.channels, hasLength(9)); // 8 channels + mean
        final request = HsEnvelopeRequest(
          channels: channels,
          t0: info.t0,
          t1: info.t1,
          bins: 100,
          derived: spec,
        );
        final first = await hsd.envelope(request);
        expect(first.approximate, isTrue);
        await hsd.onDerivedProgress.firstWhere((p) => p.done);
        final env = await hsd.envelope(request);
        expect(env.approximate, isFalse);
        expect(env.min, hasLength(9));
        for (var c = 0; c < 9; c++) {
          var lo = double.infinity, hi = double.negativeInfinity;
          for (final v in whole.channels[c]) {
            if (v < lo) lo = v;
            if (v > hi) hi = v;
          }
          final tol = (hi - lo) * 0.01;
          final envLo = env.min[c].reduce((a, b) => a < b ? a : b);
          final envHi = env.max[c].reduce((a, b) => a > b ? a : b);
          expect(envLo, closeTo(lo, tol), reason: 'channel $c');
          expect(envHi, closeTo(hi, tol), reason: 'channel $c');
        }
      },
    );

    test('a filtered window matches the same part of the whole', () async {
      final whole = await hsd.read(
        HsReadRequest(
          channels: channels,
          t0: info.t0,
          t1: info.t1,
          derived: spec,
        ),
      );
      final t0 = info.t0 + 30;
      final part = await hsd.read(
        HsReadRequest(channels: channels, t0: t0, t1: t0 + 5, derived: spec),
      );
      final offset = ((part.start - whole.start) * whole.samplingRate).round();
      for (var c = 0; c < part.channels.length; c++) {
        var worst = 0.0;
        for (var i = 0; i < part.length; i++) {
          final d = (part.channels[c][i] - whole.channels[c][offset + i]).abs();
          if (d > worst) worst = d;
        }
        expect(worst, lessThan(0.05), reason: 'channel $c');
      }
    });
  }, skip: _needs(_fixtures['small3.hsd']!));

  test('bin statistics match the samples of each bin', () async {
    final path = _fixtures['small3.hsd']!;
    final hsd = await HsdFile.open(HsByteSource.path(path));
    final index = await hsd.indexed;
    final info = index.ports.values.firstWhere((p) => p.regular);
    final channels = [HsChannelRef(info.portIdx, 0)];
    final all = await hsd.read(
      HsReadRequest(channels: channels, t0: info.t0, t1: info.t1),
    );
    // Bins of whole buckets, so pyramid and raw bins cover the same samples.
    for (final perBin in [16, 256, 1024]) {
      final bins = info.length ~/ perBin;
      final t1 = info.t0 + bins * perBin / info.samplingRate;
      final env = await hsd.envelope(
        HsEnvelopeRequest(
          channels: channels,
          t0: info.t0,
          t1: t1,
          bins: bins,
          binStats: true,
        ),
      );
      for (var b = 0; b < bins; b += 7) {
        final xs = all.channels[0].sublist(b * perBin, (b + 1) * perBin);
        final mean = xs.reduce((a, b) => a + b) / xs.length;
        var ss = 0.0;
        for (final x in xs) {
          ss += (x - mean) * (x - mean);
        }
        final std = math.sqrt(ss / xs.length);
        expect(env.binMean![0][b], closeTo(mean, 1e-3 + mean.abs() * 1e-5));
        expect(
          env.binStd![0][b],
          closeTo(std, 1e-3 + std * 1e-4),
          reason: '$perBin per bin, bin $b',
        );
      }
    }
    await hsd.close();
  }, skip: _needs(_fixtures['small3.hsd']!));

  test('openInBackground gives the same results', () async {
    final path = _fixtures['small3.hsd']!;
    final local = await HsdFile.open(HsByteSource.path(path));
    final remote = await HsdFile.openInBackground(HsByteSourceSpec.path(path));
    final a = await local.indexed;
    final b = await remote.indexed;
    expect(
      {for (final p in b.ports.values) p.portIdx: p.length},
      {for (final p in a.ports.values) p.portIdx: p.length},
    );
    final info = a.ports.values.firstWhere((p) => p.regular);
    final request = HsEnvelopeRequest(
      channels: [HsChannelRef(info.portIdx, 0)],
      t0: 3,
      t1: 40,
      bins: 300,
    );
    final ea = await local.envelope(request);
    final eb = await remote.envelope(request);
    expect(eb.min.first, ea.min.first);
    expect(eb.max.first, ea.max.first);
    await local.close();
    await remote.close();
  }, skip: _needs(_fixtures['small3.hsd']!));

  group('HsdPyramid', () {
    test('buckets match brute force at every level', () {
      final rnd = math.Random(1);
      const n = 64 * 4 * 4 * 3 + 37;
      final data = [
        for (var c = 0; c < 3; c++)
          Float64List.fromList([
            for (var i = 0; i < n; i++) 1e5 + rnd.nextDouble() * 100 - c,
          ]),
      ];
      final p = HsdPyramid(3)..addColumns(data, 0, n);
      p.finish();
      expect(p.bucketCount(p.levelCount - 1), 1);
      for (var level = 0; level < p.levelCount; level++) {
        final size = HsdPyramid.bucketSize(level);
        expect(p.bucketCount(level), (n / size).ceil(), reason: 'level $level');
        for (var b = 0; b < p.bucketCount(level); b++) {
          for (var c = 0; c < 3; c++) {
            final xs = data[c].sublist(b * size, math.min(n, (b + 1) * size));
            final mean = xs.reduce((a, b) => a + b) / xs.length;
            final std = math.sqrt(
              xs.map((x) => (x - mean) * (x - mean)).reduce((a, b) => a + b) /
                  xs.length,
            );
            final s = HsStats();
            p.reduce(level, c, b, b + 1, s);
            expect(s.min, closeTo(xs.reduce(math.min), 0.01));
            expect(s.max, closeTo(xs.reduce(math.max), 0.01));
            expect(s.mean, closeTo(mean, 0.01));
            expect(s.std, closeTo(std, 0.01));
          }
        }
      }
    });
  });
}
