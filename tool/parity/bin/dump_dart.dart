/// Decodes an .hsd file with the Dart implementation and writes the result in
/// the same JSON layout as dump_native.dart.
///
/// Usage: dart run bin/dump_dart.dart `<input.hsd> <output.json>`
library;

import 'dart:convert';
import 'dart:io';

import 'package:libhyperscanner/libhyperscanner.dart';

void main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln('usage: dump_dart <input.hsd> <output.json>');
    exit(64);
  }
  final data = await HsdReader.read(File(args[0]).openRead());
  final ports = <String, Object>{};
  for (final MapEntry(key: port, value: b) in data.ports.entries) {
    ports['$port'] = {
      'sample_ref_idx': b.sampleRefIdx,
      'sample_idx': b.sampleIdx,
      'unscaled': [
        for (var i = 0; i < b.length; i++)
          b.unscaled.sublist(i * b.channelCount, (i + 1) * b.channelCount),
      ],
      'scaled': [for (var i = 0; i < b.length; i++) b.row(i)],
    };
  }
  File(args[1]).writeAsStringSync(
    jsonEncode({
      'config': data.config.toJson(),
      'corrupt_sample_count': data.corruptSampleCount,
      'ports': ports,
    }),
  );
}
