// Port of hs_config.cpp (HsConfig) from hyperscanner_lib.
//
// Keep this file organised like the C++ source, so upstream protocol changes
// can be carried over directly. Where the C++ would throw an uncaught
// exception or read out of bounds on malformed input, this port logs a warning
// and ignores the command instead; those places are marked "C++:".

import 'package:logging/logging.dart';

import 'config_defs.dart';
import 'error_codes.dart';

final _log = Logger('libhyperscanner.config');

/// log10(2), as computed by `std::log10(2.0)` in hs_config.cpp.
const double _log10of2 = 0.30102999566398120;

/// Hyperscanner configuration, built from configuration commands (`C...`
/// lines) and error reports (`E...` lines) sent by the device or stored in
/// an .hsd file header.
class HsConfig {
  /// Commands left out of [commandHistory], e.g. periodic status updates.
  /// Compared with characters 1-2 of the command line.
  static const commandHistoryIgnoreList = [
    'SU', 'AS', 'SS', 'DF', //
    '0S', '1S', '2S', '3S', '4S', '5S', '6S', '7S',
  ];

  final SystemProperties system = SystemProperties();
  final DeviceProperties device = DeviceProperties();
  final List<ExtensionPort> extensionPorts = List.unmodifiable([
    for (var i = 0; i < numExtensionPorts; i++) ExtensionPort(i),
  ]);

  /// Errors reported by the device, in the order they were received.
  final List<DeviceError> errorLog = [];

  /// Incremented for each sample on the reference port
  /// ([DeviceProperties.sampleRefPortIdx]); gives all ports a common time base.
  int sampleRefIdx = 0;

  /// Last command line of at least 3 characters.
  String lastCommand = '';

  final StringBuffer _commandHistory = StringBuffer();

  /// Configuration commands received so far, one per line, excluding
  /// [commandHistoryIgnoreList]. This becomes the header of recorded .hsd
  /// files.
  String get commandHistory => _commandHistory.toString();

  /// Extension port [portIdx] (0-7).
  ExtensionPort port(int portIdx) => extensionPorts[portIdx];

  /// Enabled ports with channels, i.e. the ports that produce samples.
  Iterable<ExtensionPort> get enabledPorts =>
      extensionPorts.where((p) => p.boardEnabled && p.nChannels > 0);

  /// Handle a configuration command or error line (`parse_cmd`).
  ///
  /// Returns the [DeviceError] if [line] was an error report.
  DeviceError? parseCommand(String line) {
    line = _trimTrailingNewline(line);

    // Commands less than 3 characters are not valid and are not stored.
    if (line.length >= 3) {
      final cmdKey = line.substring(1, 3);
      if (!commandHistoryIgnoreList.contains(cmdKey)) {
        _commandHistory
          ..write(line)
          ..write('\n');
      }
      lastCommand = line;
    }

    if (line.startsWith('E')) {
      final pos = line.indexOf('_');
      if (pos != -1 && pos + 1 < line.length) {
        final code = _tryStoi(line.substring(1, pos));
        if (code == null) {
          // C++: std::stoi throws.
          _log.warning('Invalid error code: $line');
          return null;
        }
        final error = DeviceError(
          sampleRefIdx,
          code,
          line.substring(pos + 1),
          // C++: .at() throws for unknown codes.
          hsErrorCodeDescriptions[code] ?? 'Unknown error code $code.',
        );
        errorLog.add(error);
        return error;
      }
      _log.warning('Invalid error format: $line');
      return null;
    }

    // All configuration commands start with a C
    if (line.length < 4 || line[0] != 'C') {
      _log.warning('Unrecognized command line: $line');
      return null;
    }

    final key = line[2]; // e.g. 'R', 'T', etc.
    var value = line.substring(3); // e.g. "500", "imu", etc.
    final group = line[1];

    if (group == 'S') {
      // System commands
      switch (key) {
        case 'T': // Format: HHMMSS
          if (value.length == 6) {
            final h = _tryStoi(value.substring(0, 2));
            final m = _tryStoi(value.substring(2, 4));
            final s = _tryStoi(value.substring(4, 6));
            if (h != null && m != null && s != null) {
              system.time
                ..hour = h
                ..minute = m
                ..second = s;
            } else {
              _log.warning('Invalid system time: $value'); // C++: throws
            }
          } else {
            _log.warning('Invalid system time format: $value');
          }
        case 'D': // Format: YYYYMMDD
          if (value.length == 8) {
            final y = _tryStoi(value.substring(0, 4));
            final m = _tryStoi(value.substring(4, 6));
            final d = _tryStoi(value.substring(6, 8));
            if (y != null && m != null && d != null) {
              system.date
                ..year = y
                ..month = m
                ..day = d;
            } else {
              _log.warning('Invalid system date: $value'); // C++: throws
            }
          } else {
            _log.warning('Invalid system date format: $value');
          }
        default:
          _log.info('Unhandled system configuration command $line');
      }
    } else if (group == 'D') {
      // Device commands
      switch (key) {
        case 'B': // Battery voltage
          final v = _tryStoi(value);
          if (v != null) {
            device.batteryVoltage.add(BatteryReading(sampleRefIdx, v));
          } else {
            _log.warning('Invalid battery voltage value: $value');
          }
        case 'V': // Firmware version
          device.firmwareVersion = value;
        case 'N': // Device number
          final v = _tryStoi(value, radix: 16);
          if (v != null) {
            device.deviceNumber = v & 0xFFFF;
          } else {
            _log.warning('Invalid device number: $value');
          }
        case 'T': // Device type
          final v = _tryStoi(value, radix: 16);
          if (v != null) {
            device.deviceType = v & 0xFF;
          } else {
            _log.warning('Invalid device type: $value');
          }
        case 'A':
          device.autoStartSdCardLogging = value.startsWith('1');
        case 'U':
          device.usbEnabled = value.startsWith('1');
        case 'D':
          device.stopLoggingWithUsbPower = value.startsWith('1');
        case 'S':
          device.fatfsFsyncEnabled = value.startsWith('1');
        case 'X':
          device.statusLedSpiCommError = value.startsWith('1');
        case 'O':
          device.statusLedExtBufferOverflow = value.startsWith('1');
        case 'H': // Power battery shutdown threshold
          final v = _tryStoi(value);
          if (v != null) {
            device.powerBatteryShutdownThd = v & 0xFFFF;
          } else {
            _log.warning('Invalid battery shutdown threshold: $value');
          }
        case 'W': // Power battery low batt thresholds
          if (value.startsWith('L')) {
            value = value.substring(1);
            final v = _tryStoi(value);
            if (v != null) {
              device.powerBatteryLowBattLowThd = v & 0xFFFF;
            } else {
              _log.warning('Invalid low batt lower threshold: $value');
            }
          } else if (value.startsWith('H')) {
            value = value.substring(1);
            final v = _tryStoi(value);
            if (v != null) {
              device.powerBatteryLowBattHighThd = v & 0xFFFF;
            } else {
              _log.warning('Invalid low batt higher threshold: $value');
            }
          } else {
            _log.warning('Invalid low batt threshold format: $value');
          }
        case 'F': // ASCII data format
          device.asciiDataFormat = value.startsWith('1');
        case 'E': // Data AES encryption
          device.dataAesEncryption = value.startsWith('1');
        default:
          _log.info('Unhandled device configuration command $line');
      }
    } else if (group.codeUnitAt(0) >= 0x30 &&
        group.codeUnitAt(0) < 0x30 + numExtensionPorts) {
      // Port index 0-7
      final port = extensionPorts[group.codeUnitAt(0) - 0x30];
      switch (key) {
        case 'I': // Board ID
          final v = _tryStoi(value, radix: 16);
          if (v != null) {
            port.boardId = v;
          } else {
            _log.warning('Invalid board_id hex value: $value');
          }
        case 'E': // Board enabled
          port.boardEnabled = value.startsWith('1');
        case 'N': // Number of channels
          final v = _tryStoi(value);
          if (v != null) {
            port.nChannels = v;
          } else {
            _log.warning('Invalid number of channels: $value');
          }
        case 'T': // Data type
          port.dataType = value;
        case 'R': // Sampling rate
          final v = _tryStoi(value);
          if (v != null) {
            port.samplingRate = v;
          } else {
            _log.warning('Invalid sampling rate: $value');
          }
        case 'P': // Channel properties
          _parseChannelProperties(port, value);
        case 'W': // Channel weights (one LSB)
          var iChannel = 0;
          for (final token in _splitTabs(value)) {
            final w = _tryParseDouble(token);
            // C++: parse_double throws, or writes out of bounds.
            if (w != null && iChannel < port.channels.length) {
              port.channels[iChannel].oneLsb = w;
            } else {
              _log.warning('Invalid weight "$token" for channel $iChannel');
            }
            iChannel++;
          }
          if (iChannel != port.nChannels) {
            _log.warning(
              'Number of weights ($iChannel) does not match number of '
              'channels (${port.nChannels}) for port ${port.portIdx}',
            );
          }
        default:
          port.unparsedCommands.add(UnparsedCommand(sampleRefIdx, line));
      }
    } else {
      _log.info('Unhandled configuration command $line');
    }
    return null;
  }

  void _parseChannelProperties(ExtensionPort port, String value) {
    final tokens = _splitTabs(value);
    if (tokens.length < 5) {
      _log.warning('Invalid channel property format: $value');
      return;
    }
    final chNumber = _tryStoi(tokens[0]);
    final nBits = _tryStoi(tokens[3]);
    final coding = _tryStoi(tokens[4]);
    if (chNumber == null || nBits == null || coding == null) {
      _log.warning('Invalid channel property values: $value'); // C++: throws
      return;
    }
    final ch = ChannelProperties()
      ..chNumber = chNumber
      ..type = tokens[1]
      ..label = tokens[2]
      ..nBits = nBits
      // Significant figures, based on number of bits
      ..sigFig = (nBits * _log10of2).ceil()
      ..coding = coding
      ..unit = tokens.length > 5 ? tokens[5] : '';

    // Like the C++, the channel list is resized to chNumber + 1, even when
    // that shrinks it or the channel number is out of range.
    if (chNumber >= 0 && port.channels.length != chNumber + 1) {
      if (port.channels.length > chNumber + 1) {
        port.channels.length = chNumber + 1;
      } else {
        while (port.channels.length < chNumber + 1) {
          port.channels.add(ChannelProperties());
        }
      }
    }
    if (chNumber >= 0 && chNumber < port.nChannels) {
      port.channels[chNumber] = ch;
    } else {
      _log.warning(
        'Channel number $chNumber out of range for port ${port.portIdx}',
      );
    }
    // Recalculate sample length whenever channel properties are updated
    calculateSampleLength();
  }

  /// Choose the port that drives [sampleRefIdx]
  /// (`determine_sample_ref_port_idx`): the lowest EEG port if it has the
  /// highest sampling rate, otherwise the port with the highest rate.
  ///
  /// Returns false if no port is enabled.
  bool determineSampleRefPortIdx() {
    var eegPort = -1;
    var maxRate = -1;
    var maxRatePort = -1;

    for (var i = 0; i < numExtensionPorts; ++i) {
      final port = extensionPorts[i];
      if (port.nChannels > 0 && port.boardEnabled) {
        if (port.dataType == 'eeg' && eegPort == -1) eegPort = i;
        if (port.samplingRate > maxRate) {
          maxRate = port.samplingRate;
          maxRatePort = i;
        }
      }
    }

    if (eegPort != -1 && extensionPorts[eegPort].samplingRate == maxRate) {
      device.sampleRefPortIdx = eegPort;
    } else if (maxRatePort != -1) {
      device.sampleRefPortIdx = maxRatePort;
    } else {
      device.sampleRefPortIdx = -1; // No valid port found
      return false;
    }
    return true;
  }

  /// Update [ExtensionPort.sampleLengthBits] of all ports
  /// (`calculate_sample_length`).
  void calculateSampleLength() {
    for (final port in extensionPorts) {
      if (port.boardEnabled &&
          port.nChannels > 0 &&
          port.channels.length == port.nChannels) {
        var bits = 8; // 1 byte for sample index
        for (var i = 0; i < port.nChannels; i++) {
          bits += port.channels[i].nBits;
        }
        port.sampleLengthBits = bits & 0xFFFF; // uint16_t
        if (bits % 8 != 0) {
          _log.severe(
            'Port ${port.portIdx} sample length in bits is not a multiple '
            'of 8: $bits',
          );
        }
      } else {
        port.sampleLengthBits = 0;
      }
    }
  }

  /// Reset to the defaults (`clear`).
  void clear() {
    _commandHistory.clear();
    lastCommand = '';

    system.time
      ..hour = 0
      ..minute = 0
      ..second = 0;
    system.date
      ..year = 0
      ..month = 0
      ..day = 0;

    // Unlike the C++, firmware version and battery history are reset as well.
    device
      ..deviceNumber = -1
      ..deviceType = -1
      ..firmwareVersion = ''
      ..autoStartSdCardLogging = false
      ..usbEnabled = false
      ..stopLoggingWithUsbPower = false
      ..fatfsFsyncEnabled = false
      ..statusLedSpiCommError = false
      ..statusLedExtBufferOverflow = false
      ..powerBatteryShutdownThd = -1
      ..powerBatteryLowBattLowThd = -1
      ..powerBatteryLowBattHighThd = -1
      ..asciiDataFormat = false
      ..dataAesEncryption = false
      ..sampleRefPortIdx = -1;
    device.batteryVoltage.clear();

    for (final port in extensionPorts) {
      port
        ..boardId = 0
        ..boardEnabled = false
        ..dataType = ''
        ..nChannels = 0
        ..samplingRate = 0
        ..sampleLengthBits = 0;
      port.channels.clear();
      port.unparsedCommands.clear();
    }

    errorLog.clear();
    sampleRefIdx = 0;
  }

  /// The configuration as JSON, with the same structure as the C++
  /// `hs_config_to_json()`.
  Map<String, Object?> toJson() => {
    'system_properties': system.toJson(),
    'device_properties': device.toJson(),
    'extension_ports': [for (final p in extensionPorts) p.toJson()],
    'error_log': [for (final e in errorLog) e.toJson()],
  };
}

String _trimTrailingNewline(String line) {
  var end = line.length;
  while (end > 0) {
    final c = line.codeUnitAt(end - 1);
    if (c != 0x0A && c != 0x0D) break;
    end--;
  }
  return end == line.length ? line : line.substring(0, end);
}

/// Split like repeated `std::getline(ss, token, '\t')`: a trailing empty
/// token (after a final tab, or of an empty string) is not produced.
List<String> _splitTabs(String value) {
  final tokens = value.split('\t');
  if (tokens.last.isEmpty) tokens.removeLast();
  return tokens;
}

bool _isCSpace(int c) => c == 0x20 || (c >= 0x09 && c <= 0x0D);

/// Like `std::stoi`/`std::stol`: skips leading whitespace, parses an optional
/// sign and as many digits as possible (and a 0x prefix for base 16), and
/// ignores the rest. Returns null where the C++ would throw.
int? _tryStoi(String s, {int radix = 10}) {
  var i = 0;
  while (i < s.length && _isCSpace(s.codeUnitAt(i))) {
    i++;
  }
  var negative = false;
  if (i < s.length && (s[i] == '+' || s[i] == '-')) {
    negative = s[i] == '-';
    i++;
  }
  if (radix == 16 &&
      i + 2 < s.length &&
      s[i] == '0' &&
      (s[i + 1] == 'x' || s[i + 1] == 'X') &&
      _digit(s.codeUnitAt(i + 2), radix) != null) {
    i += 2;
  }
  var value = 0;
  var digits = 0;
  while (i < s.length) {
    final d = _digit(s.codeUnitAt(i), radix);
    if (d == null) break;
    value = value * radix + d;
    digits++;
    i++;
  }
  if (digits == 0) return null;
  return negative ? -value : value;
}

int? _digit(int c, int radix) {
  int d;
  if (c >= 0x30 && c <= 0x39) {
    d = c - 0x30;
  } else if (c >= 0x61 && c <= 0x7A) {
    d = c - 0x61 + 10;
  } else if (c >= 0x41 && c <= 0x5A) {
    d = c - 0x41 + 10;
  } else {
    return null;
  }
  return d < radix ? d : null;
}

final _doublePrefix = RegExp(r'^[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?');

/// Like `parse_double` (`istream >> double` in the classic locale): parses
/// the longest numeric prefix after leading whitespace. Null if there is none.
double? _tryParseDouble(String s) {
  var i = 0;
  while (i < s.length && _isCSpace(s.codeUnitAt(i))) {
    i++;
  }
  final m = _doublePrefix.firstMatch(s.substring(i));
  return m == null ? null : double.parse(m.group(0)!);
}
