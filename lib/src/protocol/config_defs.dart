// Port of hs_config_defs.h from hyperscanner_lib.
//
// The classes are mutable: an [HsConfig] updates them in place as
// configuration commands arrive from the device or an .hsd header.

/// Number of extension ports on a Hyperscanner (`N_EXT_PORTS`).
const int numExtensionPorts = 8;

/// Device clock time (`hs_time_t`).
class SystemTime {
  int hour = 0;
  int minute = 0;
  int second = 0;

  Map<String, Object?> toJson() => {
    'hour': hour,
    'minute': minute,
    'second': second,
  };
}

/// Device clock date (`hs_date_t`).
class SystemDate {
  int day = 0;
  int month = 0;
  int year = 0;

  Map<String, Object?> toJson() => {'year': year, 'month': month, 'day': day};
}

/// `system_properties_t`.
class SystemProperties {
  final SystemTime time = SystemTime();
  final SystemDate date = SystemDate();

  Map<String, Object?> toJson() => {
    'time': time.toJson(),
    'date': date.toJson(),
  };
}

/// A battery voltage report (`CDB` command), in millivolts.
class BatteryReading {
  /// Reference sample index at the time of the report.
  final int sampleRefIdx;
  final int millivolts;

  const BatteryReading(this.sampleRefIdx, this.millivolts);

  Map<String, Object?> toJson() => {
    'sample_ref_idx': sampleRefIdx,
    'battery_voltage': millivolts,
  };
}

/// `device_properties_t`. Command letters are given for each field.
class DeviceProperties {
  /// `DN`, -1 until reported.
  int deviceNumber = -1;

  /// `DT`, -1 until reported. Usually a new type means a new hardware variant.
  int deviceType = -1;

  /// `DV`.
  String firmwareVersion = '';

  /// `DB`, in the order they were received.
  final List<BatteryReading> batteryVoltage = [];

  /// `DA`: auto start SD card logging once initialised.
  bool autoStartSdCardLogging = false;

  /// `DU`.
  bool usbEnabled = false;

  /// `DD`: stop (and block) logging while USB power is present.
  bool stopLoggingWithUsbPower = false;

  /// `DS`: fsync after each SD card write.
  bool fatfsFsyncEnabled = false;

  /// `DX`: status LEDs on SPI communication error.
  bool statusLedSpiCommError = false;

  /// `DO`: status LEDs on extension board buffer overflow.
  bool statusLedExtBufferOverflow = false;

  /// `DH`, millivolts: the device shuts down below this battery voltage.
  int powerBatteryShutdownThd = -1;

  /// `DWL`, millivolts: the battery LED turns on below this voltage.
  int powerBatteryLowBattLowThd = -1;

  /// `DWH`, millivolts: the battery LED turns off above this voltage.
  int powerBatteryLowBattHighThd = -1;

  /// `DF`: samples are ASCII hex lines (true) or raw bytes (false).
  bool asciiDataFormat = false;

  /// `DE`.
  bool dataAesEncryption = false;

  /// Port whose samples increment the reference sample index. Not sent by
  /// the device, see [HsConfig.determineSampleRefPortIdx]. -1 if none.
  int sampleRefPortIdx = -1;

  /// Most recent battery voltage in millivolts, or null if none was reported.
  int? get latestBatteryMillivolts =>
      batteryVoltage.isEmpty ? null : batteryVoltage.last.millivolts;

  Map<String, Object?> toJson() => {
    'device_number': deviceNumber,
    'device_type': '$deviceType',
    'firmware_version': firmwareVersion,
    'battery_voltage': [for (final b in batteryVoltage) b.toJson()],
    'auto_start_sd_card_logging': autoStartSdCardLogging,
    'usb_enabled': usbEnabled,
    'stop_logging_with_usb_power': stopLoggingWithUsbPower,
    'fatfs_fsync_enabled': fatfsFsyncEnabled,
    'status_led_spi_comm_error': statusLedSpiCommError,
    'status_led_ext_buffer_overflow': statusLedExtBufferOverflow,
    'power_battery_shutdown_thd': powerBatteryShutdownThd,
    'power_battery_low_batt_low_thd': powerBatteryLowBattLowThd,
    'power_battery_low_batt_high_thd': powerBatteryLowBattHighThd,
    'ascii_data_format': asciiDataFormat,
    'data_aes_encryption': dataAesEncryption,
    'sample_ref_port_idx': sampleRefPortIdx,
  };
}

/// Channel data coding (`data_coding_t`).
abstract final class DataCoding {
  static const int unsignedInt = 0;
  static const int twosComplement = 1;
}

/// `channel_properties_t`.
class ChannelProperties {
  int chNumber = 0;

  /// Data type, e.g. "eeg".
  String type = '';
  String label = '';
  int nBits = 0;

  /// Significant figures, derived from [nBits].
  int sigFig = 0;

  /// See [DataCoding]. Other values make samples on the port undecodable.
  int coding = 0;
  String unit = '';

  /// Value of one LSB in [unit]: physical value = raw value * [oneLsb].
  double oneLsb = 0;

  Map<String, Object?> toJson() => {
    'ch_number': chNumber,
    'type': type,
    'label': label,
    'n_bits': nBits,
    'sig_fig': sigFig,
    'coding': '$coding',
    'unit': unit,
    'one_LSB': oneLsb,
  };
}

/// A port configuration command the library does not interpret.
class UnparsedCommand {
  final int sampleRefIdx;
  final String command;

  const UnparsedCommand(this.sampleRefIdx, this.command);

  Map<String, Object?> toJson() => {
    'sample_ref_idx': sampleRefIdx,
    'command': command,
  };
}

/// `extension_port_t`.
class ExtensionPort {
  final int portIdx;

  /// Id of the connected board; 0 means no board.
  int boardId = 0;

  /// Only enabled boards are sampled.
  bool boardEnabled = false;

  /// Number of channels the board transmits.
  int nChannels = 0;

  /// General data type of the port, e.g. "eeg", "imu", "event".
  String dataType = '';

  /// Sampling rate in Hz; 0 means non-periodic (e.g. events).
  int samplingRate = 0;

  /// Length of one sample in bits, including the 8-bit sample index but not
  /// the port index character. 0 until all channels are configured.
  int sampleLengthBits = 0;

  final List<ChannelProperties> channels = [];

  final List<UnparsedCommand> unparsedCommands = [];

  ExtensionPort(this.portIdx);

  /// Sample length in bytes, as used for framing (sample index + data).
  int get sampleLengthBytes => sampleLengthBits ~/ 8;

  Map<String, Object?> toJson() => {
    'port_idx': portIdx,
    'board_id': '$boardId',
    'board_enabled': boardEnabled,
    'n_channels': nChannels,
    'data_type': dataType,
    'sampling_rate': samplingRate,
    'unparsed_cmd': [for (final c in unparsedCommands) c.toJson()],
    'channels': [
      for (var ch = 0; ch < nChannels && ch < channels.length; ch++)
        channels[ch].toJson(),
    ],
  };
}

/// An error reported by the device (`E<code>_<command>` line).
class DeviceError {
  final int sampleRefIdx;
  final int code;
  final String command;
  final String description;

  const DeviceError(
    this.sampleRefIdx,
    this.code,
    this.command,
    this.description,
  );

  Map<String, Object?> toJson() => {
    'sample_ref_idx': sampleRefIdx,
    'code': code,
    'command': command,
    'description': description,
  };

  @override
  String toString() => 'E$code ($command): $description';
}
