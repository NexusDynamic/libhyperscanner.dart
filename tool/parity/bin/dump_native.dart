/// Decodes an .hsd file with the vendored C++ hyperscanner_lib and writes the
/// result as JSON, for comparison with the Dart implementation.
///
/// Usage: dart run bin/dump_native.dart `<input.hsd> <output.json>`
///
/// The C++ library keeps process-global state that is not fully reset between
/// streams (e.g. battery voltage history), so each file is decoded in a fresh
/// process. The library also prints to stdout, hence the output file argument.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:hyperscanner_parity/hyperscanner_bindings.g.dart' as hs;

String? _str(Pointer<Char> p) =>
    p == nullptr ? null : p.cast<Utf8>().toDartString();

void main(List<String> args) {
  if (args.length != 2) {
    stderr.writeln('usage: dump_native <input.hsd> <output.json>');
    exit(64);
  }
  final path = args[0].toNativeUtf8();
  if (hs.hs_stream_file_init(path.cast()) != 1) {
    stderr.writeln('hs_stream_file_init failed for ${args[0]}');
    exit(1);
  }
  malloc.free(path);

  final ports = <int, Map<String, List<Object>>>{};
  while (true) {
    final counts =
        (jsonDecode(_str(hs.hs_read_to_sample_buffer(8192))!) as List)
            .cast<Map<String, dynamic>>();
    var total = 0;
    for (final c in counts) {
      final port = c['port_idx'] as int;
      final n = c['num_samples'] as int;
      if (n == 0) continue;
      total += n;
      final unscaled =
          jsonDecode(_str(hs.hs_sample_buffer_to_json_unscaled(port))!)
              as Map<String, dynamic>;
      final scaled =
          jsonDecode(_str(hs.hs_sample_buffer_to_json(port))!)
              as Map<String, dynamic>;
      final out = ports.putIfAbsent(
        port,
        () => {
          'sample_ref_idx': <Object>[],
          'sample_idx': <Object>[],
          'unscaled': <Object>[],
          'scaled': <Object>[],
        },
      );
      for (final s in (unscaled['samples'] as List).cast<Map>()) {
        out['sample_ref_idx']!.add(s['sample_ref_idx'] as int);
        out['sample_idx']!.add(s['sample_idx'] as int);
        out['unscaled']!.add(s['data'] as List);
      }
      for (final s in (scaled['samples'] as List).cast<Map>()) {
        out['scaled']!.add(s['data'] as List);
      }
    }
    hs.hs_sample_buffer_clear_all_ports();
    if (total == 0) break;
  }

  final result = {
    'config': jsonDecode(_str(hs.hs_config_to_json())!),
    'corrupt_sample_count': hs.hs_corrupt_sample_count(),
    'ports': {for (final e in ports.entries) '${e.key}': e.value},
  };
  hs.hs_stream_close();
  File(args[1]).writeAsStringSync(jsonEncode(result));
}
