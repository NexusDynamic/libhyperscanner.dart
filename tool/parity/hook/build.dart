import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

/// Builds the vendored hyperscanner_lib C++ library, mirroring its
/// CMakeLists.txt, so the parity tests can compare it with the Dart port.
void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final targetOS = input.config.code.targetOS;
    const lib = '../../src/vendor/hyperscanner_lib/source_lib';

    final defines = <String, String?>{'BUILDING_HYPERSCANNER': null};
    final flags = <String>[];
    final frameworks = <String>[];
    final libraries = <String>[];
    switch (targetOS) {
      case OS.windows:
        defines['_CRT_SECURE_NO_WARNINGS'] = null;
        flags.add('/EHsc');
        libraries.addAll(['setupapi', 'cfgmgr32']);
      case OS.macOS:
        defines['_UNIX'] = null;
        frameworks.addAll(['IOKit', 'CoreFoundation']);
      case OS.linux:
        defines['_UNIX'] = null;
      default:
        throw UnsupportedError('Parity harness only builds for desktop');
    }

    await CBuilder.library(
      name: 'hyperscanner',
      assetName: 'hyperscanner_bindings.g.dart',
      language: Language.cpp,
      std: 'c++20',
      sources: [
        for (final f in [
          'hyperscanner',
          'hs_config',
          'hs_sample',
          'hs_samples',
          'stream_interface',
          'stream_serial',
          'stream_file',
        ])
          '$lib/src/$f.cpp',
      ],
      includes: ['$lib/include'],
      defines: defines,
      flags: flags,
      frameworks: frameworks,
      libraries: libraries,
    ).run(
      input: input,
      output: output,
      logger: Logger('')
        ..level = Level.WARNING
        ..onRecord.listen((record) => print(record.message)),
    );
  });
}
