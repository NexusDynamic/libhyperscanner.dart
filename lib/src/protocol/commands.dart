// Device commands sent by hyperscanner_lib (stream_serial.cpp and
// hyperscanner.cpp). Every command ends with a newline.

/// Commands understood by the Hyperscanner.
abstract final class HsCommands {
  /// Stop sampling (`AS0`).
  static const String stopAcquisition = 'AS0\n';

  /// Send samples as raw bytes rather than ASCII hex (`DF0`), to save
  /// bandwidth. Sent while connecting.
  static const String binaryDataFormat = 'DF0\n';

  /// Send samples as ASCII hex lines (`DF1`).
  static const String asciiDataFormat = 'DF1\n';

  /// Request the device configuration (`DC`).
  static const String requestDeviceConfig = 'DC\n';

  /// Request the channel configuration of all ports (`AC`).
  static const String requestChannelConfig = 'AC\n';

  /// Request the device time (`ST`).
  static const String requestTime = 'ST\n';

  /// Request the device date (`SD`).
  static const String requestDate = 'SD\n';

  /// Start sampling (`hs_stream_serial_start_sampling`).
  static const String startSampling = 'SU1\nAS1\n';

  /// Stop sampling (`hs_stream_serial_stop_sampling`).
  static const String stopSampling = 'AS0\nSU1\n';

  /// Set the device clock to [time], in its local time
  /// (`hs_stream_serial_set_timedate`).
  static String setTimeDate(DateTime time) {
    String two(int v) => v.toString().padLeft(2, '0');
    return 'ST${two(time.hour)}${two(time.minute)}${two(time.second)}\n'
        'SD${time.year.toString().padLeft(4, '0')}${two(time.month)}'
        '${two(time.day)}\n';
  }

  /// Terminate [command] with a newline if it has none.
  static String line(String command) =>
      command.endsWith('\n') ? command : '$command\n';
}
