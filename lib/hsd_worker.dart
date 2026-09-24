/// The web worker side of `HsdFile.openInBackground` on the web.
///
/// Browsers have no isolates, so to index and read a large .hsd file off the
/// UI thread, compile a script that runs [runHsdWorker]:
///
/// ```dart
/// // tool/hsd_worker.dart
/// import 'package:libhyperscanner/hsd_worker.dart';
///
/// void main() => runHsdWorker();
/// ```
///
/// `dart compile js -O4 tool/hsd_worker.dart -o web/hsd_worker.js`, serve
/// it with the app and set `HsdFile.webWorkerUrl = 'hsd_worker.js'`.
library;

export 'src/file/hsd_worker_main.dart' show runHsdWorker;
