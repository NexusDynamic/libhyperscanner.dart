/// Hyperscanner device protocol, sample decoding, .hsd file reading and
/// writing, and serial transports for desktop, web and app-provided ports.
///
/// Everything here works on all platforms, including the web.
/// [SerialPortProvider.platform] gives native serial ports on Linux, macOS
/// and Windows, and WebSerial in browsers.
library;

export 'src/dsp/live_processor.dart';
export 'src/dsp/quality.dart';
export 'src/dsp/sos.dart';
export 'src/file/byte_source.dart';
export 'src/file/hsd_file.dart' show HsdFile, HsdFileOptions;
export 'src/file/hsd_index.dart';
export 'src/file/hsd_pyramid.dart' show HsStats, HsdPyramid;
export 'src/file/hsd_requests.dart';
export 'src/protocol/commands.dart';
export 'src/protocol/config.dart' show HsConfig;
export 'src/protocol/config_defs.dart';
export 'src/protocol/error_codes.dart';
export 'src/protocol/events.dart';
export 'src/protocol/hsd.dart';
export 'src/protocol/sample.dart' show SampleBlock;
export 'src/protocol/stream_parser.dart';
export 'src/session.dart';
export 'src/transport/transport.dart';
