import 'dart:typed_data';

/// A batch of consecutive samples from one extension port, stored column-wise
/// per field and row-major for channel data.
///
/// Corresponds to the C++ `HsSamples` buffer of one port.
class SampleBlock {
  /// Extension port index (0-7).
  final int portIdx;

  /// Number of channels per sample.
  final int channelCount;

  /// Per-port sample counter sent by the device (0-255, wraps).
  final Uint8List sampleIdx;

  /// Reference sample index: the number of samples received so far on the
  /// reference port, giving all ports a common time base.
  final List<int> sampleRefIdx;

  /// Scaled channel values in physical units, row-major:
  /// sample `i`, channel `c` is at `i * channelCount + c`.
  final Float64List data;

  /// Raw decoded channel values, laid out like [data]. Multiply by the
  /// channel's `oneLsb` to get physical values.
  final List<int> unscaled;

  SampleBlock({
    required this.portIdx,
    required this.channelCount,
    required this.sampleIdx,
    required this.sampleRefIdx,
    required this.data,
    required this.unscaled,
  });

  /// Number of samples.
  int get length => sampleIdx.length;

  bool get isEmpty => sampleIdx.isEmpty;

  /// Scaled value of [channel] in sample [sample].
  double value(int sample, int channel) =>
      data[sample * channelCount + channel];

  /// Scaled values of sample [sample], as a view into [data].
  Float64List row(int sample) => Float64List.sublistView(
    data,
    sample * channelCount,
    (sample + 1) * channelCount,
  );

  /// Scaled values of [channel] across all samples (a copy).
  Float64List channel(int channel) {
    final out = Float64List(length);
    for (var i = 0; i < length; i++) {
      out[i] = data[i * channelCount + channel];
    }
    return out;
  }

  /// Concatenate blocks of the same port and channel count.
  static SampleBlock concat(List<SampleBlock> blocks) {
    if (blocks.isEmpty) {
      throw ArgumentError.value(blocks, 'blocks', 'must not be empty');
    }
    if (blocks.length == 1) return blocks.first;
    final first = blocks.first;
    final n = blocks.fold<int>(0, (sum, b) => sum + b.length);
    final ch = first.channelCount;
    final int32 = blocks.every((b) => b.unscaled is Int32List);
    final sampleIdx = Uint8List(n);
    final refIdx = List<int>.filled(n, 0);
    final data = Float64List(n * ch);
    final List<int> unscaled = int32
        ? Int32List(n * ch)
        : List<int>.filled(n * ch, 0);
    var offset = 0;
    for (final b in blocks) {
      if (b.portIdx != first.portIdx || b.channelCount != ch) {
        throw ArgumentError('Blocks differ in port or channel count');
      }
      sampleIdx.setRange(offset, offset + b.length, b.sampleIdx);
      refIdx.setRange(offset, offset + b.length, b.sampleRefIdx);
      data.setRange(offset * ch, (offset + b.length) * ch, b.data);
      unscaled.setRange(offset * ch, (offset + b.length) * ch, b.unscaled);
      offset += b.length;
    }
    return SampleBlock(
      portIdx: first.portIdx,
      channelCount: ch,
      sampleIdx: sampleIdx,
      sampleRefIdx: refIdx,
      data: data,
      unscaled: unscaled,
    );
  }

  @override
  String toString() =>
      'SampleBlock(port $portIdx, $length samples x $channelCount channels)';
}

/// Accumulates decoded samples of one port into [SampleBlock]s.
class SampleBlockBuilder {
  final int portIdx;
  final int channelCount;

  /// Unscaled values are kept in an [Int32List] when every channel has
  /// fewer than 32 bits, otherwise in a `List<int>`.
  final bool int32;

  int _length = 0;
  Uint8List _sampleIdx = Uint8List(16);
  List<int> _refIdx = List<int>.filled(16, 0);
  Float64List _data;
  List<int> _unscaled;

  SampleBlockBuilder(this.portIdx, this.channelCount, {required this.int32})
    : _data = Float64List(16 * channelCount),
      _unscaled = int32
          ? Int32List(16 * channelCount)
          : List<int>.filled(16 * channelCount, 0);

  int get length => _length;

  bool get isEmpty => _length == 0;

  /// Append one sample; [data] and [unscaled] hold at least [channelCount]
  /// values.
  void add(
    int sampleIdx,
    int sampleRefIdx,
    List<double> data,
    List<int> unscaled,
  ) {
    if (_length == _sampleIdx.length) _grow();
    _sampleIdx[_length] = sampleIdx;
    _refIdx[_length] = sampleRefIdx;
    final base = _length * channelCount;
    for (var c = 0; c < channelCount; c++) {
      _data[base + c] = data[c];
      _unscaled[base + c] = unscaled[c];
    }
    _length++;
  }

  void _grow() {
    final cap = _sampleIdx.length * 2;
    _sampleIdx = Uint8List(cap)..setRange(0, _length, _sampleIdx);
    _refIdx = List<int>.filled(cap, 0)..setRange(0, _length, _refIdx);
    final n = _length * channelCount;
    _data = Float64List(cap * channelCount)..setRange(0, n, _data);
    _unscaled =
        (int32
              ? Int32List(cap * channelCount)
              : List<int>.filled(cap * channelCount, 0))
          ..setRange(0, n, _unscaled);
  }

  /// Return the accumulated samples and reset the builder.
  SampleBlock take() {
    final n = _length * channelCount;
    final block = SampleBlock(
      portIdx: portIdx,
      channelCount: channelCount,
      sampleIdx: Uint8List.fromList(
        Uint8List.sublistView(_sampleIdx, 0, _length),
      ),
      sampleRefIdx: List<int>.of(_refIdx.take(_length)),
      data: Float64List.fromList(Float64List.sublistView(_data, 0, n)),
      unscaled: int32
          ? Int32List.fromList(
              Int32List.sublistView(_unscaled as Int32List, 0, n),
            )
          : List<int>.of(_unscaled.take(n)),
    );
    _length = 0;
    return block;
  }
}
