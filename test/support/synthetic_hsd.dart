import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'fake_device.dart';

/// A synthetic .hsd recording: an EEG port (the reference) with a 10 Hz
/// sine per channel, an IMU port at a quarter of the rate, and an event
/// port. Every [dropEvery]th EEG sample is dropped, and a battery command
/// appears in the middle.
Uint8List syntheticHsd({
  int eegSamples = 20000,
  int eegRate = 500,
  int dropEvery = 997,
}) {
  final eeg = FakePort(0, 'eeg', eegRate, [
    for (var c = 0; c < 4; c++) FakeChannel('ch$c', 24, oneLsb: 0.5),
  ]);
  final imu = FakePort(6, 'imu', eegRate ~/ 4, [
    for (var c = 0; c < 3; c++) FakeChannel('a$c', 16, oneLsb: 0.001),
  ]);
  final events = FakePort(7, 'event', 0, [
    const FakeChannel('trig', 4, coding: 0),
    const FakeChannel('btn', 4, coding: 0),
  ]);
  final out = StringBuffer(hsdHeader([eeg, imu, events]));
  for (var i = 0; i < eegSamples; i++) {
    if (i == eegSamples ~/ 2) out.write('CDB3900\n');
    if (i % 4 == 0) {
      out.write(imu.encodeAscii(i ~/ 4, [i % 1000, -(i % 700), 42]));
    }
    if (i % 1000 == 500) out.write(events.encodeAscii(i ~/ 1000, [i % 16, 1]));
    if (dropEvery > 0 && i % dropEvery == dropEvery - 1) continue;
    out.write(
      eeg.encodeAscii(i, [
        for (var c = 0; c < 4; c++)
          (1000 * math.sin(2 * math.pi * 10 * i / eegRate + c)).round() +
              c * 50000,
      ]),
    );
  }
  return Uint8List.fromList(ascii.encode(out.toString()));
}
