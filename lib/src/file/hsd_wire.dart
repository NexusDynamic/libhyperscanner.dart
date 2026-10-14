// Encoding of HsdFile messages as plain values (maps, lists, numbers,
// strings, booleans and typed lists), for a web worker's postMessage. Pure
// Dart, so it can be tested on the VM.
//
// Decoders accept any `num` where an int is expected: numbers from a
// JavaScript message arrive as doubles under dart2wasm.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:signal_core/signal_core.dart';

import '../protocol/config.dart';
import '../protocol/config_defs.dart';
import '../protocol/events.dart';
import 'hsd_file.dart';
import 'hsd_index.dart';

typedef WireMap = Map<String, Object?>;

int _int(Object? v) => (v as num).toInt();

double _double(Object? v) => (v as num).toDouble();

List<Object?> _list(Object? v) => v as List<Object?>;

List<int> _ints(Object? v) => [for (final x in _list(v)) _int(x)];

List<int>? _intsOrNull(Object? v) => v == null ? null : _ints(v);

Float32List _f32(Object? v) => v is Float32List
    ? v
    : Float32List.fromList([for (final x in _list(v)) _double(x)]);

Float64List _f64(Object? v) => v is Float64List
    ? v
    : Float64List.fromList([for (final x in _list(v)) _double(x)]);

List<Float32List> _f32s(Object? v) => [for (final x in _list(v)) _f32(x)];

/// Sample values as sent: a typed list of either width kept as it is,
/// anything else as 64-bit.
List<double> _samples(Object? v) => v is Float32List
    ? v
    : v is Float64List
    ? v
    : Float64List.fromList([for (final x in _list(v)) _double(x)]);

List<List<double>> _samplesList(Object? v) => [
  for (final x in _list(v)) _samples(x),
];

/// Values [from] to [to] of [c], copied into a list of the same width.
List<double> _copy(List<double> c, int from, int to) => c is Float32List
    ? Float32List.fromList(Float32List.sublistView(c, from, to))
    : Float64List.fromList(c.sublist(from, to));

// -- index ------------------------------------------------------------------

/// Turns successive snapshots of one file's [HsdIndex] into messages that
/// carry only what was added since the previous one: new events, gaps and
/// irregular samples. The header lines go with the first message.
class HsdIndexEncoder {
  final List<String> headerLines;
  bool _headerSent = false;
  int _events = 0;
  int _gaps = 0;
  final Map<int, int> _irregular = {};

  HsdIndexEncoder(this.headerLines);

  WireMap encode(HsdIndex index) {
    final events = [
      for (var i = _events; i < index.events.length; i++)
        _encodeEvent(index.events[i]),
    ];
    _events = index.events.length;
    final gaps = <int>[];
    for (var i = _gaps; i < index.gaps.length; i++) {
      final g = index.gaps[i];
      gaps
        ..add(g.portIdx)
        ..add(g.ordinal)
        ..add(g.count);
    }
    _gaps = index.gaps.length;
    final irregular = <WireMap>[];
    for (final s in index.irregular.values) {
      final from = _irregular[s.portIdx] ?? 0;
      if (s.length <= from) continue;
      irregular.add({
        'port': s.portIdx,
        'times': Float64List.fromList(
          Float64List.sublistView(s.times, from, s.length),
        ),
        'channels': [for (final c in s.channels) _copy(c, from, s.length)],
      });
      _irregular[s.portIdx] = s.length;
    }
    final header = _headerSent ? null : headerLines;
    _headerSent = true;
    return {
      'header': header,
      'name': index.name,
      'fileLength': index.fileLength,
      'indexedBytes': index.indexedBytes,
      'complete': index.complete,
      'randomAccess': index.randomAccess,
      'refPortIdx': index.refPortIdx,
      'refRate': index.refRate,
      'sampleRefIdx': index.config.sampleRefIdx,
      'ports': [
        for (final p in index.ports.values)
          [
            p.portIdx,
            p.channelCount,
            p.samplingRate,
            p.firstSampleRefIdx,
            p.t0,
            p.length,
            p.lostCount,
            p.layoutSkipped,
          ],
      ],
      'irregular': irregular,
      'events': events,
      'gaps': gaps,
      'corrupt': index.corruptSampleCount,
      'elapsedUs': index.elapsed.inMicroseconds,
    };
  }

  static List<Object?> _encodeEvent(HsEvent e) => switch (e) {
    HsConfigCommand() => ['c', e.line, e.sampleRefIdx],
    HsDeviceErrorEvent(:final error) => [
      'e',
      error.sampleRefIdx,
      error.code,
      error.command,
      error.description,
    ],
    HsSampleDiscontinuity() => [
      'd',
      e.portIdx,
      e.previousSampleIdx,
      e.sampleIdx,
      e.sampleRefIdx,
    ],
    HsCorruptSamples() => ['x', e.count, e.total, e.reason],
  };
}

/// Rebuilds [HsdIndex] snapshots from [HsdIndexEncoder] messages, in order.
///
/// The configuration is not sent: it is rebuilt by replaying the header
/// and the configuration commands among the events, as the indexer's
/// parser applied them.
class HsdIndexDecoder {
  final HsConfig config = HsConfig();
  final List<HsEvent> _events = [];
  final List<HsdGap> _gaps = [];
  final Map<int, _GrowingSamples> _irregular = {};

  HsdIndex decode(Map<Object?, Object?> m) {
    final header = m['header'];
    if (header != null) {
      for (final line in _list(header)) {
        config.parseCommand(line as String);
      }
      config.determineSampleRefPortIdx();
    }
    for (final raw in _list(m['events'])) {
      final e = _decodeEvent(_list(raw));
      switch (e) {
        case HsConfigCommand():
          config.sampleRefIdx = e.sampleRefIdx;
          config.parseCommand(e.line);
        case HsDeviceErrorEvent(:final error):
          config.sampleRefIdx = error.sampleRefIdx;
          config.errorLog.add(error);
        default:
      }
      _events.add(e);
    }
    final refPortIdx = _int(m['refPortIdx']);
    config.device.sampleRefPortIdx = refPortIdx;
    config.sampleRefIdx = _int(m['sampleRefIdx']);

    final gaps = _ints(m['gaps']);
    for (var i = 0; i + 2 < gaps.length; i += 3) {
      _gaps.add(HsdGap(gaps[i], gaps[i + 1], gaps[i + 2]));
    }
    for (final raw in _list(m['irregular'])) {
      final s = raw as Map<Object?, Object?>;
      final port = _int(s['port']);
      final channels = _samplesList(s['channels']);
      (_irregular[port] ??= _GrowingSamples(
        port,
        channels.length,
      )).add(_f64(s['times']), channels);
    }
    final ports = <int, HsdPortIndex>{};
    for (final raw in _list(m['ports'])) {
      final p = _list(raw);
      final info = HsdPortIndex(
        portIdx: _int(p[0]),
        channelCount: _int(p[1]),
        samplingRate: _int(p[2]),
        firstSampleRefIdx: _int(p[3]),
        t0: _double(p[4]),
        length: _int(p[5]),
        lostCount: _int(p[6]),
        layoutSkipped: _int(p[7]),
      );
      ports[info.portIdx] = info;
    }
    return HsdIndex(
      name: m['name'] as String,
      fileLength: _int(m['fileLength']),
      indexedBytes: _int(m['indexedBytes']),
      complete: m['complete'] as bool,
      randomAccess: m['randomAccess'] as bool,
      config: config,
      refPortIdx: refPortIdx,
      refRate: _double(m['refRate']),
      ports: ports,
      irregular: {for (final s in _irregular.values) s.portIdx: s.snapshot()},
      events: ListPrefix(_events, _events.length),
      gaps: ListPrefix(_gaps, _gaps.length),
      corruptSampleCount: _int(m['corrupt']),
      elapsed: Duration(microseconds: _int(m['elapsedUs'])),
    );
  }

  static HsEvent _decodeEvent(List<Object?> e) => switch (e[0]) {
    'c' => HsConfigCommand(e[1] as String, _int(e[2])),
    'e' => HsDeviceErrorEvent(
      DeviceError(_int(e[1]), _int(e[2]), e[3] as String, e[4] as String),
    ),
    'd' => HsSampleDiscontinuity(
      _int(e[1]),
      _int(e[2]),
      _int(e[3]),
      _int(e[4]),
    ),
    _ => HsCorruptSamples(_int(e[1]), _int(e[2]), e[3] as String),
  };
}

/// Irregular samples received so far, in buffers grown by doubling;
/// snapshots are views of them.
class _GrowingSamples {
  final int portIdx;
  int _length = 0;
  Float64List _times = Float64List(64);

  // 64-bit: values sent as 32-bit floats fit, and exact ones stay exact.
  List<Float64List> _channels;

  _GrowingSamples(this.portIdx, int channelCount)
    : _channels = [for (var c = 0; c < channelCount; c++) Float64List(64)];

  void add(Float64List times, List<List<double>> channels) {
    final n = _length + times.length;
    if (n > _times.length) {
      final cap = math.max(n, _times.length * 2);
      _times = Float64List(cap)..setRange(0, _length, _times);
      _channels = [
        for (final c in _channels) Float64List(cap)..setRange(0, _length, c),
      ];
    }
    _times.setRange(_length, n, times);
    for (var c = 0; c < _channels.length && c < channels.length; c++) {
      _channels[c].setRange(_length, n, channels[c]);
    }
    _length = n;
  }

  HsdIrregularSamples snapshot() => HsdIrregularSamples(
    portIdx,
    Float64List.sublistView(_times, 0, _length),
    [for (final c in _channels) Float64List.sublistView(c, 0, _length)],
  );
}

// -- requests ---------------------------------------------------------------

WireMap _encodeSpec(DerivedSpec s) => {
  'highpass': s.highpass,
  'notch': s.notch,
  'averageReference': s.averageReference,
  'exclude': s.exclude.toList(),
  'referenceOf': s.referenceOf,
  'meanOf': s.meanOf,
};

DerivedSpec _decodeSpec(Map<Object?, Object?> m) => DerivedSpec(
  highpass: _double(m['highpass']),
  notch: _double(m['notch']),
  averageReference: m['averageReference'] as bool,
  exclude: _ints(m['exclude']).toSet(),
  referenceOf: _intsOrNull(m['referenceOf']),
  meanOf: _intsOrNull(m['meanOf']),
);

List<int> _encodeChannels(List<ChannelRef> channels) => [
  for (final c in channels) ...[c.stream, c.channel],
];

List<ChannelRef> _decodeChannels(Object? v) {
  final flat = _ints(v);
  return [
    for (var i = 0; i + 1 < flat.length; i += 2)
      ChannelRef(flat[i], flat[i + 1]),
  ];
}

WireMap encodeEnvelopeRequest(EnvelopeRequest r) => {
  'channels': _encodeChannels(r.channels),
  't0': r.t0,
  't1': r.t1,
  'bins': r.bins,
  'derived': _encodeSpec(r.derived),
  'binStats': r.binStats,
};

EnvelopeRequest decodeEnvelopeRequest(Map<Object?, Object?> m) =>
    EnvelopeRequest(
      channels: _decodeChannels(m['channels']),
      t0: _double(m['t0']),
      t1: _double(m['t1']),
      bins: _int(m['bins']),
      derived: _decodeSpec(m['derived'] as Map<Object?, Object?>),
      binStats: m['binStats'] as bool,
    );

WireMap encodeReadRequest(ReadRequest r) => {
  'channels': _encodeChannels(r.channels),
  't0': r.t0,
  't1': r.t1,
  'derived': _encodeSpec(r.derived),
};

ReadRequest decodeReadRequest(Map<Object?, Object?> m) => ReadRequest(
  channels: _decodeChannels(m['channels']),
  t0: _double(m['t0']),
  t1: _double(m['t1']),
  derived: _decodeSpec(m['derived'] as Map<Object?, Object?>),
);

// -- results ----------------------------------------------------------------

WireMap encodeEnvelope(Envelope e) {
  final stats = Float64List(e.stats.length * 5);
  for (var i = 0; i < e.stats.length; i++) {
    final s = e.stats[i];
    stats
      ..[i * 5] = s.min
      ..[i * 5 + 1] = s.max
      ..[i * 5 + 2] = s.mean
      ..[i * 5 + 3] = s.std
      ..[i * 5 + 4] = s.count.toDouble();
  }
  return {
    'samples': e.samples,
    'start': e.start,
    'step': e.step,
    'min': e.min,
    // In samples mode min and max are the same lists: send them once.
    'max': identical(e.min, e.max) ? null : e.max,
    'stats': stats,
    'samplingRate': e.samplingRate,
    'approximate': e.approximate,
    'binMean': e.binMean,
    'binStd': e.binStd,
  };
}

Envelope decodeEnvelope(Map<Object?, Object?> m) {
  final stats = _f64(m['stats']);
  final min = _f32s(m['min']);
  return Envelope(
    samples: m['samples'] as bool,
    start: _double(m['start']),
    step: _double(m['step']),
    min: min,
    max: m['max'] == null ? min : _f32s(m['max']),
    stats: [
      for (var i = 0; i + 4 < stats.length; i += 5)
        SignalStats(
          stats[i],
          stats[i + 1],
          stats[i + 2],
          stats[i + 3],
          stats[i + 4].toInt(),
        ),
    ],
    samplingRate: _double(m['samplingRate']),
    approximate: m['approximate'] as bool,
    binMean: m['binMean'] == null ? null : _f32s(m['binMean']),
    binStd: m['binStd'] == null ? null : _f32s(m['binStd']),
  );
}

WireMap encodeSignalWindow(SignalWindow w) => {
  'start': w.start,
  'samplingRate': w.samplingRate,
  'channels': w.channels,
};

SignalWindow decodeSignalWindow(Map<Object?, Object?> m) => SignalWindow(
  _double(m['start']),
  _double(m['samplingRate']),
  _samplesList(m['channels']),
);

WireMap encodeDerivedProgress(DerivedProgress p) => {
  'key': p.key,
  'progress': p.progress,
  'done': p.done,
};

DerivedProgress decodeDerivedProgress(Map<Object?, Object?> m) =>
    DerivedProgress(
      m['key'] as String,
      _double(m['progress']),
      m['done'] as bool,
    );

WireMap encodeOptions(HsdFileOptions o) => {
  'chunkBytes': o.chunkBytes,
  'cacheBytes': o.cacheBytes,
  'derivedCacheCount': o.derivedCacheCount,
  'indexSliceUs': o.indexSlice.inMicroseconds,
  'filteredCacheBytes': o.filteredCacheBytes,
  'precision': o.precision.name,
};

HsdFileOptions decodeOptions(Map<Object?, Object?> m) => HsdFileOptions(
  chunkBytes: _int(m['chunkBytes']),
  cacheBytes: _int(m['cacheBytes']),
  derivedCacheCount: _int(m['derivedCacheCount']),
  indexSlice: Duration(microseconds: _int(m['indexSliceUs'])),
  filteredCacheBytes: _int(m['filteredCacheBytes']),
  precision:
      SamplePrecision.values.asNameMap()[m['precision']] ??
      SamplePrecision.exact,
);
