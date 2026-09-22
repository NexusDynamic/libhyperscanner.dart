@TestOn('vm')
library;

import 'dart:io';

import 'package:libhyperscanner/libhyperscanner.dart';
import 'package:test/test.dart';

const _dir = 'src/vendor/hyperscanner_lib/source_lib';

void main() {
  final file = File('$_dir/corrupt_test_file.hsd');

  test('corrupt_test_file.hsd', () async {
    final data = await HsdReader.read(file.openRead());
    expect(data.corruptSampleCount, 3);
    expect(data.config.device.firmwareVersion, '2.1');
    expect(data.config.device.sampleRefPortIdx, 5);
    expect(
      {for (final e in data.ports.entries) e.key: e.value.length},
      {0: 1331, 1: 1331, 2: 1331, 3: 1331, 5: 5333, 6: 1334, 7: 5},
    );
    // Values checked against the C++ library (see tool/parity).
    expect(data.ports[0]!.unscaled.sublist(0, 8), [
      -8603, -10710, 2780, -3277, -15574, -9413, -5739, -5732, //
    ]);
    expect(data.ports[5]!.sampleRefIdx.take(3), [1, 2, 3]);
  }, skip: file.existsSync() ? false : 'hyperscanner_lib submodule missing');

  test(
    'error_test_file.hsd: old channel property format decodes nothing',
    () async {
      // Like the C++ library: the extra column makes the coding field invalid.
      final data = await HsdReader.read(
        File('$_dir/error_test_file.hsd').openRead(),
      );
      expect(data.ports, isEmpty);
      expect(data.corruptSampleCount, 53222);
      expect(data.config.errorLog, hasLength(8));
    },
    skip: file.existsSync() ? false : 'hyperscanner_lib submodule missing',
  );
}
