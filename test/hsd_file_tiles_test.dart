import 'dart:typed_data';

import 'package:libhyperscanner/libhyperscanner.dart';
import 'package:libhyperscanner/src/file/hsd_file.dart';
import 'package:test/test.dart';

import 'support/synthetic_hsd.dart';

void main() {
  // About 3.6 tiles of 16384 samples at 500 Hz.
  final bytes = syntheticHsd(eegSamples: 60000, dropEvery: 0);
  const spec = HsDerivedSpec(highpass: 1, notch: 50, meanOf: [0, 2]);
  const channels = [
    HsChannelRef(0, 0),
    HsChannelRef(0, 1),
    HsChannelRef(0, 2),
    HsChannelRef(0, 3),
  ];

  Future<LocalHsdFile> open({int? cacheBytes}) async {
    final f = await LocalHsdFile.open(
      HsByteSource.bytes(bytes),
      options: HsdFileOptions(
        chunkBytes: 65536,
        filteredCacheBytes: cacheBytes ?? 64 << 20,
      ),
    );
    await f.indexed;
    return f;
  }

  Future<HsSignalWindow> read(LocalHsdFile f, double t0, double t1) =>
      f.read(HsReadRequest(channels: channels, t0: t0, t1: t1, derived: spec));

  test('filtered windows across tiles match filtering the whole', () async {
    final f = await open();
    final info = f.index.ports[0]!;
    // Filtered in one piece.
    final raw = await f.read(
      HsReadRequest(channels: channels, t0: info.t0, t1: info.t1),
    );
    final sos = Sos.display(500, highpass: spec.highpass, notch: spec.notch);
    final whole = [for (final c in raw.channels) _filtfilt(sos, c)];
    // Across the boundary between the first two tiles (16384 / 500 Hz).
    for (final t0 in [info.t0 + 30, info.t0 + 60, info.t0 + 64]) {
      final part = await read(f, t0, t0 + 4);
      final offset = ((part.start - raw.start) * 500).round();
      for (var c = 0; c < 4; c++) {
        var worst = 0.0;
        for (var i = 0; i < part.length; i++) {
          final d = (part.channels[c][i] - whole[c][offset + i]).abs();
          if (d > worst) worst = d;
        }
        // The sines have an amplitude of 500 (1000 LSB x 0.5).
        expect(worst, lessThan(0.5), reason: 'channel $c at $t0');
      }
      // The mean trace is the mean of the filtered channels.
      for (var i = 0; i < part.length; i += 101) {
        final m = (part.channels[0][i] + part.channels[2][i]) / 2;
        expect(part.channels[4][i], closeTo(m, 1e-3));
      }
    }
    await f.close();
  });

  test('overlapping windows reuse filtered tiles', () async {
    final f = await open();
    final t0 = f.index.ports[0]!.t0 + 10;
    await read(f, t0, t0 + 10);
    final misses = f.tileMisses;
    // Let the prefetch of the neighbouring tile finish.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final prefetched = f.tileMisses;
    for (var i = 1; i <= 10; i++) {
      await read(f, t0 + i, t0 + 10 + i);
    }
    expect(misses, greaterThan(0));
    expect(f.tileMisses, prefetched, reason: 'no tile filtered again');
    expect(f.tileHits, greaterThanOrEqualTo(10));
    await f.close();
  });

  test('the tile cache stays within its budget', () async {
    // Four channels x 16384 float32s = 256 KiB per tile: room for two.
    final f = await open(cacheBytes: 600 * 1024);
    final info = f.index.ports[0]!;
    for (var t = info.t0; t < info.t1 - 10; t += 20) {
      await read(f, t, t + 10);
    }
    expect(f.tileCacheBytes, lessThanOrEqualTo(600 * 1024));
    expect(f.tileCacheBytes, greaterThan(0));
    await f.close();
  });
}

Float64List _filtfilt(Sos sos, List<double> x) {
  final y = Float64List.fromList(x);
  sos.filtfilt(y);
  return y;
}
