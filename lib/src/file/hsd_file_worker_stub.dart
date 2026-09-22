import 'byte_source.dart';
import 'hsd_file.dart';

const bool isolatesSupported = false;

Future<HsdFile> openInIsolate(HsByteSourceSpec spec, HsdFileOptions options) =>
    throw UnsupportedError('Isolates are not supported on this platform');
