import 'package:serial_transport/serial_transport.dart';

export 'package:serial_transport/serial_transport.dart';

/// Recognising a Hyperscanner among serial ports.
extension HyperscannerPort on SerialPortInfo {
  /// Whether the port is a Hyperscanner (its USB product string is
  /// "hyperscanner"), or null if the platform cannot tell (the web).
  bool? get isHyperscanner => product?.toLowerCase() == 'hyperscanner'
      ? true
      : (product == null ? null : false);
}

/// For [SerialPortProvider.requestPort]: prefer Hyperscanners.
bool isHyperscannerPort(SerialPortInfo port) => port.isHyperscanner == true;
