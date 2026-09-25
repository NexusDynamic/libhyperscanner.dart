/// Hyperscanner device protocol, sample decoding, .hsd file reading and
/// writing, and serial transports for desktop, web and app-provided ports.
///
/// The format-agnostic parts (summary pyramids, display filters, byte
/// sources, envelope and read requests) come from `package:signal_core`
/// and are re-exported here, also under their old `Hs` names.
///
/// Everything here works on all platforms, including the web.
/// [SerialPortProvider.platform] gives native serial ports on Linux, macOS
/// and Windows, and WebSerial in browsers.
library;

export 'package:signal_core/signal_core.dart';

export 'src/compat.dart';
export 'src/file/hsd_file.dart' show HsdFile, HsdFileOptions;
export 'src/file/hsd_index.dart';
export 'src/protocol/commands.dart';
export 'src/protocol/config.dart' show HsConfig;
export 'src/protocol/config_defs.dart';
export 'src/protocol/error_codes.dart';
export 'src/protocol/events.dart';
export 'src/protocol/hsd.dart';
export 'src/protocol/sample.dart' show SampleBlock;
export 'src/protocol/stream_parser.dart';
export 'src/session.dart';
export 'src/serial.dart';
