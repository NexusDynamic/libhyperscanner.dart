// Benchmark indexing a large .hsd file in a browser, to compare with
// bench_hsd_file.dart on the VM. Compile with dart2js or dart2wasm and open
// a page that loads it with ?file=<url of an .hsd>[&chunk=<bytes>]
// [&worker=<url of a script built from tool/hsd_worker.dart>]; results are
// logged to the console and POSTed to /result.
//   dart compile js -O4 tool/bench_hsd_file_web.dart -o out/bench.js
//   dart compile wasm tool/bench_hsd_file_web.dart -o out/bench.wasm
import 'dart:js_interop';

import 'package:libhyperscanner/libhyperscanner.dart';
import 'package:web/web.dart' as web;

Future<void> main() async {
  final params = Uri.parse(web.window.location.href).queryParameters;
  final url = params['file']!;
  final chunk = int.tryParse(params['chunk'] ?? '');
  HsdFile.webWorkerUrl = params['worker'];
  void report(String line) {
    web.console.log(line.toJS);
    web.window.fetch(
      '/result'.toJS,
      web.RequestInit(method: 'POST', body: line.toJS),
    );
  }

  try {
    final blob = await (await web.window.fetch(url.toJS).toDart).blob().toDart;
    final sw = Stopwatch()..start();
    final file = await HsdFile.openInBackground(
      HsByteSourceSpec.blob(blob, name: url),
      options: chunk == null
          ? const HsdFileOptions()
          : HsdFileOptions(chunkBytes: chunk),
    );
    final index = await file.indexed;
    final s = sw.elapsedMilliseconds / 1000;
    final port = index.ports.values.firstWhere((p) => p.regular);
    final env = await file.envelope(
      HsEnvelopeRequest(
        channels: [HsChannelRef(port.portIdx, 0)],
        t0: 0,
        t1: 10,
        bins: 1000,
      ),
    );
    final mb = blob.size / 1e6;
    report(
      'indexed ${mb.toStringAsFixed(0)} MB in ${s.toStringAsFixed(2)} s = '
      '${(mb / s).toStringAsFixed(1)} MB/s ($index; ${index.events.length} '
      'events, ${index.config.device.firmwareVersion}, '
      'envelope ${env.length} x ${env.min.length}, mean ${env.stats[0].mean})',
    );
  } catch (e) {
    report('error: $e');
  }
  report('done');
}
