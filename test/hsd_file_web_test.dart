@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:libhyperscanner/libhyperscanner.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'support/synthetic_hsd.dart';

void main() {
  test('HsdFile reads a Blob in slices like HsdReader reads bytes', () async {
    final bytes = syntheticHsd();
    final reference = HsdReader.readBytes(bytes);
    final blob = web.Blob([bytes.toJS].toJS);
    final file = await HsdFile.openInBackground(
      HsByteSourceSpec.blob(blob, name: 'synthetic.hsd'),
      options: const HsdFileOptions(chunkBytes: 8192),
    );
    final index = await file.indexed;
    expect(index.name, 'synthetic.hsd');
    expect(
      index.ports[0]!.length - index.ports[0]!.lostCount,
      reference.ports[0]!.length,
    );
    expect(index.ports[0]!.lostCount, greaterThan(0));
    expect(index.irregular[7]!.length, reference.ports[7]!.length);

    final window = await file.read(
      HsReadRequest(
        channels: const [HsChannelRef(6, 0)],
        t0: 0,
        t1: index.duration,
      ),
    );
    final imu = reference.ports[6]!;
    expect(window.length, imu.length);
    for (var i = 0; i < imu.length; i += 97) {
      expect(window.channels[0][i], closeTo(imu.value(i, 0), 1e-6));
    }
    final env = await file.envelope(
      HsEnvelopeRequest(
        channels: const [HsChannelRef(0, 0), HsChannelRef(0, 1)],
        t0: 0,
        t1: index.duration,
        bins: 50,
      ),
    );
    expect(env.samples, isFalse);
    expect(env.max[0].reduce((a, b) => a > b ? a : b), closeTo(500, 1));
    await file.close();
  });
}
