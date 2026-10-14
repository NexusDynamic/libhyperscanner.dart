import 'dart:typed_data';

import 'package:libhyperscanner/libhyperscanner.dart';
import 'package:libhyperscanner/src/file/hsd_file.dart';
import 'package:libhyperscanner/src/file/hsd_wire.dart';
import 'package:test/test.dart';

import 'support/synthetic_hsd.dart';

/// Numbers from a JavaScript message arrive as doubles under dart2wasm.
Object? asJs(Object? v) => switch (v) {
  int() => v.toDouble(),
  TypedData() => v,
  List<Object?>() => [for (final x in v) asJs(x)],
  Map<Object?, Object?>() => {for (final e in v.entries) e.key: asJs(e.value)},
  _ => v,
};

void main() {
  test('index snapshots survive the wire as deltas', () async {
    final file = await LocalHsdFile.open(
      HsByteSource.bytes(syntheticHsd(), name: 'synthetic.hsd'),
      options: const HsdFileOptions(chunkBytes: 4096),
    );
    final encoder = HsdIndexEncoder(file.indexer.headerLines);
    final decoder = HsdIndexDecoder();
    var sizes = <int>[];
    HsdIndex decoded = decoder.decode(
      asJs(encoder.encode(file.index)) as Map<Object?, Object?>,
    );
    final sub = file.onIndex.listen((index) {
      final m = encoder.encode(index);
      sizes.add((m['events'] as List).length);
      decoded = decoder.decode(asJs(m) as Map<Object?, Object?>);
    });
    final index = await file.indexed;
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    decoded = decoder.decode(
      asJs(encoder.encode(index)) as Map<Object?, Object?>,
    );

    expect(decoded.complete, isTrue);
    expect(decoded.name, index.name);
    expect(decoded.indexedBytes, index.indexedBytes);
    expect(decoded.duration, index.duration);
    expect(decoded.refPortIdx, index.refPortIdx);
    expect(decoded.ports.keys, index.ports.keys);
    for (final p in index.ports.values) {
      final d = decoded.ports[p.portIdx]!;
      expect(
        [d.length, d.lostCount, d.channelCount, d.samplingRate, d.t0],
        [p.length, p.lostCount, p.channelCount, p.samplingRate, p.t0],
      );
    }
    expect(decoded.gaps.length, index.gaps.length);
    expect(decoded.gaps.last.ordinal, index.gaps.last.ordinal);
    expect(
      decoded.events.map((e) => e.toString()),
      index.events.map((e) => e.toString()),
    );
    for (final s in index.irregular.values) {
      final d = decoded.irregular[s.portIdx]!;
      expect(d.times, s.times);
      for (var c = 0; c < s.channels.length; c++) {
        expect(d.channels[c], s.channels[c]);
      }
    }
    // The configuration is rebuilt from the header and commands.
    expect(decoded.config.commandHistory, index.config.commandHistory);
    expect(decoded.config.sampleRefIdx, index.config.sampleRefIdx);
    expect(
      decoded.config.device.batteryVoltage.map((b) => b.toJson()),
      index.config.device.batteryVoltage.map((b) => b.toJson()),
    );
    expect(decoded.config.device.batteryVoltage, isNotEmpty);
    // Deltas: no event is sent twice.
    expect(
      sizes.fold(0, (a, b) => a + b),
      lessThanOrEqualTo(index.events.length),
    );
    await file.close();
  });

  test('requests and results survive the wire', () async {
    final file = await LocalHsdFile.open(
      HsByteSource.bytes(syntheticHsd()),
      options: const HsdFileOptions(chunkBytes: 4096),
    );
    final index = await file.indexed;
    final channels = [
      for (var c = 0; c < index.ports[0]!.channelCount; c++) HsChannelRef(0, c),
    ];
    const spec = HsDerivedSpec(
      highpass: 0.5,
      notch: 50,
      averageReference: true,
      exclude: {1},
      meanOf: [0, 2],
    );
    final request = decodeEnvelopeRequest(
      asJs(
            encodeEnvelopeRequest(
              HsEnvelopeRequest(
                channels: channels,
                t0: 0,
                t1: index.duration,
                bins: 100,
                derived: spec,
                binStats: true,
              ),
            ),
          )
          as Map<Object?, Object?>,
    );
    expect(request.channels, channels);
    expect(request.derived, spec);
    expect(request.binStats, isTrue);

    for (final bins in [100, 100000]) {
      final env = await file.envelope(
        HsEnvelopeRequest(channels: channels, t0: 0, t1: 1, bins: bins),
      );
      final back = decodeEnvelope(
        asJs(encodeEnvelope(env)) as Map<Object?, Object?>,
      );
      expect(back.samples, env.samples);
      expect(back.min.length, env.min.length);
      expect(back.max[0], env.max[0]);
      expect(back.stats[1].mean, env.stats[1].mean);
      expect(back.stats[1].count, env.stats[1].count);
    }

    final window = await file.read(
      decodeReadRequest(
        asJs(
              encodeReadRequest(
                HsReadRequest(channels: channels, t0: 0.5, t1: 1.5),
              ),
            )
            as Map<Object?, Object?>,
      ),
    );
    final back = decodeSignalWindow(
      asJs(encodeSignalWindow(window)) as Map<Object?, Object?>,
    );
    expect(back.start, window.start);
    expect(back.channels[2], window.channels[2]);

    final options = decodeOptions(
      asJs(encodeOptions(const HsdFileOptions(chunkBytes: 1234)))
          as Map<Object?, Object?>,
    );
    expect(options.chunkBytes, 1234);
    expect(options.precision, SamplePrecision.exact);
    final compact = decodeOptions(
      asJs(
            encodeOptions(
              const HsdFileOptions(precision: SamplePrecision.compact),
            ),
          )
          as Map<Object?, Object?>,
    );
    expect(compact.precision, SamplePrecision.compact);
    await file.close();
  });

  test('remaining time is estimated from the rate so far', () async {
    final file = await HsdFile.open(HsByteSource.bytes(Uint8List(0)));
    final index = await file.indexed;
    expect(index.remaining, Duration.zero);
    await file.close();
  });
}
