/// Compares the pure-Dart implementation in package:libhyperscanner with the
/// vendored C++ hyperscanner_lib on every .hsd file available.
///
/// Run from tool/parity: `dart test`. After updating the hyperscanner_lib
/// submodule, a failure here shows where the Dart port needs to follow.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:libhyperscanner/libhyperscanner.dart';
import 'package:test/test.dart';

final _root = Directory.current.uri.resolve('../../');

/// .hsd files to compare: the upstream test files plus any fixtures.
List<File> _hsdFiles() => [
  for (final dir in [
    'src/vendor/hyperscanner_lib/source_lib/',
    'test/fixtures/',
  ])
    if (Directory.fromUri(_root.resolve(dir)).existsSync())
      ...Directory.fromUri(
        _root.resolve(dir),
      ).listSync().whereType<File>().where((f) => f.path.endsWith('.hsd')),
]..sort((a, b) => a.path.compareTo(b.path));

/// Decode [file] with the C++ library, in a separate process because its
/// global state is not fully reset between streams.
Future<Map<String, dynamic>> _decodeNative(File file, Directory tmp) async {
  final out = File('${tmp.path}/${file.uri.pathSegments.last}.json');
  final result = await Process.run(
    Platform.resolvedExecutable,
    ['run', 'bin/dump_native.dart', file.path, out.path],
    stdoutEncoding: latin1,
    stderrEncoding: latin1,
  );
  if (result.exitCode != 0) {
    fail('dump_native failed for ${file.path}:\n${result.stderr}');
  }
  return jsonDecode(out.readAsStringSync()) as Map<String, dynamic>;
}

/// The config JSON, normalised for comparison: the C++ keeps battery, error
/// and unparsed command logs in unordered maps, and prints one_LSB with 6
/// significant digits.
Object? _normaliseConfig(Object? config) {
  final c = jsonDecode(jsonEncode(config)) as Map<String, dynamic>;
  List<String> unordered(Object? list) =>
      [for (final e in list as List) jsonEncode(e)]..sort();
  final device = c['device_properties'] as Map<String, dynamic>;
  device['battery_voltage'] = unordered(device['battery_voltage']);
  c['error_log'] = unordered(c['error_log']);
  for (final port in (c['extension_ports'] as List).cast<Map>()) {
    port['unparsed_cmd'] = unordered(port['unparsed_cmd']);
    for (final ch in (port['channels'] as List).cast<Map>()) {
      ch['one_LSB'] = double.parse(
        (ch['one_LSB'] as num).toStringAsPrecision(6),
      );
    }
  }
  return c;
}

void _expectMatchesNative(
  Map<String, dynamic> native,
  HsdData dart, {
  required String reason,
}) {
  expect(
    _normaliseConfig(dart.config.toJson()),
    equals(_normaliseConfig(native['config'])),
    reason: '$reason: config',
  );
  expect(
    dart.corruptSampleCount,
    native['corrupt_sample_count'],
    reason: '$reason: corrupt sample count',
  );

  final nativePorts = (native['ports'] as Map).cast<String, Map>();
  expect(
    dart.ports.keys.map((k) => '$k').toSet(),
    nativePorts.keys.toSet(),
    reason: '$reason: ports with samples',
  );
  for (final MapEntry(key: portIdx, value: block) in dart.ports.entries) {
    final n = nativePorts['$portIdx']!;
    final r = '$reason, port $portIdx';
    expect(block.sampleRefIdx, n['sample_ref_idx'], reason: '$r: ref idx');
    expect(block.sampleIdx, n['sample_idx'], reason: '$r: sample idx');
    final ch = block.channelCount;
    final unscaled = [
      for (var i = 0; i < block.length; i++)
        block.unscaled.sublist(i * ch, (i + 1) * ch),
    ];
    expect(unscaled, n['unscaled'], reason: '$r: unscaled values');

    // The C++ prints scaled values with the channel's significant figures.
    final sigFig = [
      for (final c in dart.config.port(portIdx).channels) c.sigFig,
    ];
    final scaled = (n['scaled'] as List).cast<List>();
    var mismatches = 0;
    for (var i = 0; i < block.length; i++) {
      for (var c = 0; c < ch; c++) {
        final expected = (scaled[i][c] as num).toDouble();
        final actual = block.value(i, c);
        final tol = actual == 0
            ? 0
            : 0.51 *
                  math.pow(
                    10,
                    (math.log(actual.abs()) / math.ln10).floor() -
                        sigFig[c] +
                        1,
                  );
        if ((actual - expected).abs() > tol) mismatches++;
      }
    }
    expect(mismatches, 0, reason: '$r: scaled values');
  }
}

void main() {
  late Directory tmp;
  setUpAll(() => tmp = Directory.systemTemp.createTempSync('hs_parity'));
  tearDownAll(() => tmp.deleteSync(recursive: true));

  final files = _hsdFiles();
  test('there are .hsd files to compare', () => expect(files, isNotEmpty));

  for (final file in files) {
    final name = file.uri.pathSegments.last;

    test('$name decodes the same as the C++ library', () async {
      final native = await _decodeNative(file, tmp);
      final dart = await HsdReader.read(file.openRead());
      _expectMatchesNative(native, dart, reason: name);
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('$name recorded by Dart decodes the same in C++ and Dart', () async {
      final recorded = File('${tmp.path}/recorded_$name');
      final writer = HsdWriter(recorded.openWrite());

      // Record as a live session would: start once the header is known.
      final bytes = file.readAsBytesSync();
      final recParser = HsStreamParser.hsd();
      var i = 0;
      while (recParser.inHeader && i < bytes.length) {
        recParser.add(bytes.sublist(i, i + 1));
        i++;
      }
      recParser.startRecording(writer);
      recParser.add(bytes.sublist(i));
      recParser.close();
      recParser.stopRecording();
      await writer.close();

      final original = await HsdReader.read(file.openRead());
      final dart = await HsdReader.read(recorded.openRead());
      // The C++ cannot open a file that has only a header.
      if (original.ports.isNotEmpty) {
        final native = await _decodeNative(recorded, tmp);
        _expectMatchesNative(native, dart, reason: 'recorded $name');
      }

      // Nothing but corrupt lines is lost by recording.
      expect(dart.corruptSampleCount, 0);
      for (final MapEntry(key: port, value: block) in original.ports.entries) {
        expect(dart.ports[port]!.unscaled, block.unscaled);
      }
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
}
