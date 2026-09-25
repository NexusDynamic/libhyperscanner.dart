@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:libhyperscanner/libhyperscanner.dart';
import 'package:test/test.dart';

import 'support/fake_device.dart';

/// Whether `socat` can create a virtual serial port pair here.
final _hasSocat =
    !Platform.isWindows &&
    Process.runSync('sh', ['-c', 'command -v socat']).exitCode == 0;

/// A pty pair created by socat: bytes written to one end come out of the
/// other, through the real serial port code of the native shim.
class PtyPair {
  final Process _socat;
  final String a;
  final String b;

  PtyPair._(this._socat, this.a, this.b);

  static Future<PtyPair> create() async {
    final dir = Directory.systemTemp.createTempSync('hs_pty');
    final a = '${dir.path}/a';
    final b = '${dir.path}/b';
    final socat = await Process.start('socat', [
      'pty,raw,echo=0,link=$a',
      'pty,raw,echo=0,link=$b',
    ]);
    for (var i = 0; i < 100; i++) {
      if (File(a).existsSync() && File(b).existsSync()) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return PtyPair._(socat, a, b);
  }

  void dispose() => _socat.kill();
}

void main() {
  final provider = SerialPortProvider.platform();

  group(
    'over a pty pair',
    () {
      late PtyPair pty;
      setUp(() async => pty = await PtyPair.create());
      tearDown(() => pty.dispose());

      test('a session works end to end', () async {
        // The fake device sits on the far end of the pty.
        final device = FakeHyperscanner(
          samples: [
            for (var i = 0; i < 100; i++) testPorts[0].encode(i, [i, -i, i, i]),
          ],
        );
        final far = await provider.open(SerialPortInfo(id: pty.b));
        addTearDown(far.close);
        far.input.listen(device.write);
        device.input.listen(far.write);

        final session = await HyperscannerSession.connect(
          await provider.open(SerialPortInfo(id: pty.a)),
        );
        addTearDown(session.close);
        expect(session.config.enabledPorts.map((p) => p.portIdx), [0, 7]);

        final blocks = <SampleBlock>[];
        session.samples.listen(blocks.add);
        await session.startSampling();
        for (var i = 0; i < 100; i++) {
          if (blocks.fold<int>(0, (n, b) => n + b.length) >= 100) break;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        final eeg = SampleBlock.concat(blocks);
        expect(eeg.sampleIdx, [for (var i = 0; i < 100; i++) i]);
        expect(eeg.unscaled.sublist(4 * 99), [99, -99, 99, 99]);
        await session.close();
        expect(device.received, containsAllInOrder(['AS1', 'AS0']));
      });
    },
    skip: _hasSocat ? false : 'socat not available',
    tags: ['pty'],
  );
}
