import 'config_defs.dart';

/// Non-sample events produced while parsing a Hyperscanner stream.
sealed class HsEvent {
  const HsEvent();
}

/// A configuration command (`C...` line) was received and applied to the
/// configuration, e.g. a battery report (`CDB4008`) or a gain change.
final class HsConfigCommand extends HsEvent {
  /// The command line, without the trailing newline.
  final String line;

  /// Reference sample index when the command was received.
  final int sampleRefIdx;

  const HsConfigCommand(this.line, this.sampleRefIdx);

  @override
  String toString() => 'HsConfigCommand($line @ $sampleRefIdx)';
}

/// The device reported an error (`E<code>_<command>` line).
final class HsDeviceErrorEvent extends HsEvent {
  final DeviceError error;

  const HsDeviceErrorEvent(this.error);

  @override
  String toString() => 'HsDeviceErrorEvent($error)';
}

/// Malformed samples were skipped. Parsing resynchronises on the next line
/// (ASCII format) or byte (binary format), so samples are lost but the
/// stream continues.
final class HsCorruptSamples extends HsEvent {
  /// Number of samples skipped since the previous event.
  final int count;

  /// Total skipped since parsing started.
  final int total;

  /// Why the most recent one was skipped.
  final String reason;

  const HsCorruptSamples(this.count, this.total, this.reason);

  @override
  String toString() => 'HsCorruptSamples($count, total $total: $reason)';
}

/// A port's sample index did not follow on from the previous sample, so
/// samples were lost (e.g. dropped by the device or skipped as corrupt).
final class HsSampleDiscontinuity extends HsEvent {
  final int portIdx;
  final int previousSampleIdx;
  final int sampleIdx;
  final int sampleRefIdx;

  const HsSampleDiscontinuity(
    this.portIdx,
    this.previousSampleIdx,
    this.sampleIdx,
    this.sampleRefIdx,
  );

  /// Number of samples missing between the two (modulo 256).
  int get missing => (sampleIdx - previousSampleIdx - 1) % 256;

  @override
  String toString() =>
      'HsSampleDiscontinuity(port $portIdx: $previousSampleIdx -> $sampleIdx)';
}
