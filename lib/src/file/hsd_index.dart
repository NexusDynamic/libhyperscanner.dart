import 'dart:typed_data';

import 'package:signal_core/signal_core.dart';

import '../protocol/config.dart';
import '../protocol/config_defs.dart';
import '../protocol/events.dart';

/// Timing and totals of one port in an indexed .hsd file.
///
/// Regular ports (sampling rate > 0) are placed on their own unwrapped
/// 8-bit sample counter: sample `k` (its *ordinal*) is at
/// `t0 + k / samplingRate` seconds. Lost samples leave gaps in the counter
/// and are filled by linear interpolation, so ordinals are evenly spaced.
///
/// Irregular ports (e.g. events, rate 0) are timed by the reference sample
/// index instead, and all their samples are kept in
/// [HsdIndex.irregular].
class HsdPortIndex implements StreamTiming {
  final int portIdx;

  /// Channels per sample. Samples with a different channel count (after a
  /// mid-file configuration change) are skipped, see [layoutSkipped].
  @override
  final int channelCount;

  /// Samples per second, or 0 for irregular ports.
  @override
  final int samplingRate;

  /// Reference sample index of the first sample.
  final int firstSampleRefIdx;

  /// Time of the first sample in seconds, from the reference port's rate.
  @override
  final double t0;

  /// Number of samples: ordinals including interpolated ones for regular
  /// ports, received samples for irregular ports.
  @override
  int length;

  /// Samples filled in by interpolation.
  int lostCount;

  /// Samples skipped because their channel count differed.
  int layoutSkipped;

  HsdPortIndex({
    required this.portIdx,
    required this.channelCount,
    required this.samplingRate,
    required this.firstSampleRefIdx,
    required this.t0,
    this.length = 0,
    this.lostCount = 0,
    this.layoutSkipped = 0,
  });

  @override
  bool get regular => samplingRate > 0;

  /// Time just after the last sample (regular ports).
  double get t1 => regular ? t0 + length / samplingRate : t0;

  HsdPortIndex copy() => HsdPortIndex(
    portIdx: portIdx,
    channelCount: channelCount,
    samplingRate: samplingRate,
    firstSampleRefIdx: firstSampleRefIdx,
    t0: t0,
    length: length,
    lostCount: lostCount,
    layoutSkipped: layoutSkipped,
  );

  @override
  String toString() =>
      'HsdPortIndex(port $portIdx, $channelCount ch, $samplingRate Hz, '
      '$length samples, t0 $t0, lost $lostCount)';
}

/// Samples lost on a regular port and filled by interpolation.
class HsdGap {
  final int portIdx;

  /// Ordinal of the first missing sample.
  final int ordinal;

  /// Number of missing samples.
  final int count;

  const HsdGap(this.portIdx, this.ordinal, this.count);

  @override
  String toString() => 'HsdGap(port $portIdx at $ordinal: $count)';
}

/// All samples of an irregular port (e.g. events), kept in memory.
class HsdIrregularSamples {
  final int portIdx;

  /// Time of each sample in seconds (reference sample index / reference
  /// rate).
  final Float64List times;

  /// Values per channel, in physical units (64-bit unless the file was
  /// opened with [SamplePrecision.compact]).
  final List<List<double>> channels;

  const HsdIrregularSamples(this.portIdx, this.times, this.channels);

  int get length => times.length;
}

/// What is known about an .hsd file from indexing it. While indexing runs,
/// [complete] is false and the numbers grow with each snapshot.
class HsdIndex {
  /// Display name of the file.
  final String name;

  /// Size of the file in bytes.
  final int fileLength;

  /// Bytes indexed so far.
  final int indexedBytes;

  /// Whether the whole file has been indexed.
  final bool complete;

  /// False for binary (`CDF0`) files, which can only be decoded from the
  /// start, so views need the whole file in memory.
  final bool randomAccess;

  /// Configuration: the header plus commands indexed so far.
  final HsConfig config;

  /// The port whose samples drive the reference sample index, or -1.
  final int refPortIdx;

  /// Sampling rate of [refPortIdx], used to convert reference indices to
  /// seconds.
  final double refRate;

  /// Ports that have produced samples.
  final Map<int, HsdPortIndex> ports;

  /// Samples of irregular ports.
  final Map<int, HsdIrregularSamples> irregular;

  /// Commands and device errors after the header, and sample
  /// discontinuities, in file order.
  final List<HsEvent> events;

  /// Lost samples on regular ports.
  final List<HsdGap> gaps;

  /// Malformed samples skipped.
  final int corruptSampleCount;

  /// Processing time of the index so far.
  final Duration elapsed;

  const HsdIndex({
    required this.name,
    required this.fileLength,
    required this.indexedBytes,
    required this.complete,
    required this.randomAccess,
    required this.config,
    required this.refPortIdx,
    required this.refRate,
    required this.ports,
    required this.irregular,
    required this.events,
    required this.gaps,
    required this.corruptSampleCount,
    required this.elapsed,
  });

  /// Fraction of the file indexed, 0-1.
  double get progress => fileLength == 0 ? 1 : indexedBytes / fileLength;

  /// Estimated time until indexing completes, from the average rate so
  /// far; zero once complete, null until there is enough to go by.
  Duration? get remaining {
    if (complete) return Duration.zero;
    final p = progress;
    if (p < 0.01 || elapsed < const Duration(seconds: 1)) return null;
    return elapsed * ((1 - p) / p);
  }

  /// Time from the start of the recording to the end of the last sample.
  double get duration {
    var d = 0.0;
    for (final p in ports.values) {
      if (p.regular && p.t1 > d) d = p.t1;
    }
    for (final s in irregular.values) {
      if (s.length > 0 && s.times.last > d) d = s.times.last;
    }
    return d;
  }

  /// Total lost (interpolated) samples over all ports.
  int get lostSampleCount => ports.values.fold(0, (s, p) => s + p.lostCount);

  /// Start of the recording from the device clock (`CSD`/`CST`), if set.
  /// The device has no time zone; the time is returned as local time.
  DateTime? get startTime {
    final d = config.system.date;
    final t = config.system.time;
    if (d.year == 0) return null;
    return DateTime(d.year, d.month, d.day, t.hour, t.minute, t.second);
  }

  /// Channel properties of [portIdx].
  List<ChannelProperties> channels(int portIdx) =>
      config.port(portIdx).channels;

  @override
  String toString() =>
      'HsdIndex($name, ${ports.length} ports, '
      '${duration.toStringAsFixed(1)} s, '
      '${(progress * 100).toStringAsFixed(0)}% indexed)';
}
