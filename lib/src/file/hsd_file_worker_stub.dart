import 'package:signal_core/signal_core.dart';

import 'hsd_file.dart';

const bool webWorkersSupported = false;

Future<HsdFile> openInWebWorker(
  BlobSourceSpec spec,
  HsdFileOptions options,
  String url,
) => throw UnsupportedError('Web workers are only supported on the web');

/// Never thrown off the web.
class WorkerUnavailable implements Exception {}

const bool isolatesSupported = false;

Future<HsdFile> openInIsolate(ByteSourceSpec spec, HsdFileOptions options) =>
    throw UnsupportedError('Isolates are not supported on this platform');
