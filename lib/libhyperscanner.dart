/// Hyperscanner device protocol, sample decoding, .hsd file reading and
/// writing, and serial transports for desktop, web and app-provided ports.
///
/// Everything here works on all platforms, including the web.
/// [SerialPortProvider.platform] gives native serial ports on Linux, macOS
/// and Windows, and WebSerial in browsers.
library;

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
