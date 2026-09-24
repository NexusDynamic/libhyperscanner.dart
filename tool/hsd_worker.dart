// A web worker for HsdFile.openInBackground on the web:
//   dart compile js -O4 tool/hsd_worker.dart -o web/hsd_worker.js
import 'package:libhyperscanner/hsd_worker.dart';

void main() => runHsdWorker();
