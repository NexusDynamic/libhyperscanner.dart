import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:logging/logging.dart';

import 'protocol/commands.dart';
import 'protocol/config.dart';
import 'protocol/events.dart';
import 'protocol/hsd.dart';
import 'protocol/sample.dart';
import 'protocol/stream_parser.dart';
import 'package:serial_transport/serial_transport.dart';

final _log = Logger('libhyperscanner.session');

/// Thrown when the device does not respond as expected.
class HyperscannerException implements Exception {
  final String message;

  const HyperscannerException(this.message);

  @override
  String toString() => 'HyperscannerException: $message';
}

/// A connection to a live Hyperscanner over a [SerialTransport].
///
/// Create one with [connect], which reads the device configuration. Then
/// listen to [samples] and [events], and call [startSampling].
///
/// Unlike the C++ library, sessions hold no global state: several devices can
/// be connected at the same time.
class HyperscannerSession {
  final SerialTransport transport;

  HsStreamParser _parser;
  late final StreamSubscription<Uint8List> _subscription;
  final _samples = StreamController<SampleBlock>.broadcast(sync: true);
  final _events = StreamController<HsEvent>.broadcast(sync: true);
  final _done = Completer<void>();

  // Receive statistics for the handshake.
  int _rxBytes = 0;
  final Stopwatch _sinceRx = Stopwatch();

  HsdWriter? _recording;
  bool _sampling = false;
  bool _closed = false;

  HyperscannerSession._(this.transport) : _parser = HsStreamParser() {
    _subscription = transport.input.listen(
      _onData,
      onError: _onError,
      onDone: _onTransportDone,
    );
  }

  /// Connect to the Hyperscanner on [transport] and read its configuration,
  /// like `hs_stream_serial_init` of the C++ library: stop sampling, switch
  /// to the compact binary format, and request the device, channel, time and
  /// date configuration.
  ///
  /// For each request, waits up to [responseTimeout] for a reply and then
  /// until the device has been quiet for [quietPeriod]. Throws a
  /// [HyperscannerException] and closes [transport] if the device does not
  /// answer at all.
  static Future<HyperscannerSession> connect(
    SerialTransport transport, {
    Duration responseTimeout = const Duration(seconds: 2),
    Duration quietPeriod = const Duration(milliseconds: 50),
  }) async {
    final session = HyperscannerSession._(transport);
    try {
      await session._handshake(responseTimeout, quietPeriod);
    } catch (_) {
      await session.close();
      rethrow;
    }
    return session;
  }

  Future<void> _handshake(Duration responseTimeout, Duration quiet) async {
    // Make sure that sampling is stopped
    await _send(HsCommands.stopAcquisition);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    // Change the data format to raw format, to save bandwidth
    await _send(HsCommands.binaryDataFormat);

    var answered = 0;
    for (final request in [
      HsCommands.requestDeviceConfig,
      HsCommands.requestChannelConfig,
      HsCommands.requestTime,
      HsCommands.requestDate,
    ]) {
      await _send(request);
      if (await _awaitResponse(responseTimeout, quiet)) {
        answered++;
      } else {
        _log.warning('No response to ${request.trim()}');
      }
      if (_closed) throw const HyperscannerException('Connection closed');
    }
    if (answered == 0) {
      throw const HyperscannerException('No response from the Hyperscanner');
    }

    final config = _parser.config;
    config.determineSampleRefPortIdx();
    // Start afresh, so stray bytes from before the handshake (e.g. samples
    // still in flight) do not count as corrupt samples.
    _parser = HsStreamParser(config: config);
  }

  /// Wait for the first byte of a response, then until the line has been
  /// quiet for [quiet]. Returns false if nothing arrived within [timeout].
  Future<bool> _awaitResponse(Duration timeout, Duration quiet) async {
    final start = _rxBytes;
    final waited = Stopwatch()..start();
    while (_rxBytes == start) {
      if (waited.elapsed >= timeout || _closed) return false;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    while (_sinceRx.elapsed < quiet && !_closed) {
      await Future<void>.delayed(quiet - _sinceRx.elapsed);
    }
    return true;
  }

  /// Device configuration, updated as configuration commands arrive (e.g.
  /// battery reports).
  HsConfig get config => _parser.config;

  /// Decoded samples, one block per port per chunk of received data.
  /// Broadcast; delivered synchronously as data is parsed.
  Stream<SampleBlock> get samples => _samples.stream;

  /// Configuration commands, device errors, corrupt samples and sample index
  /// discontinuities. Broadcast. Transport errors are delivered as errors.
  Stream<HsEvent> get events => _events.stream;

  /// Completes when the session is closed or the device disconnects.
  Future<void> get done => _done.future;

  bool get isClosed => _closed;

  bool get isSampling => _sampling;

  bool get isRecording => _recording != null;

  /// Malformed samples skipped since the handshake.
  int get corruptSampleCount => _parser.corruptSampleCount;

  /// Start sampling (`SU1`, `AS1`).
  Future<void> startSampling() async {
    await _send(HsCommands.startSampling);
    _sampling = true;
  }

  /// Stop sampling (`AS0`, `SU1`).
  Future<void> stopSampling() async {
    await _send(HsCommands.stopSampling);
    _sampling = false;
  }

  /// Set the device clock to [time] (default: now), in local time.
  Future<void> setTimeDate([DateTime? time]) =>
      _send(HsCommands.setTimeDate(time ?? DateTime.now()));

  /// Send a raw command (a newline is added if missing), e.g. `C5G24` to
  /// change a gain. Responses arrive as [HsConfigCommand] or
  /// [HsDeviceErrorEvent] events.
  Future<void> sendCommand(String command) => _send(HsCommands.line(command));

  /// Ask the device to resend its device and channel configuration. The
  /// device may refuse while sampling (error 14).
  Future<void> requestConfig() async {
    await _send(HsCommands.requestDeviceConfig);
    await _send(HsCommands.requestChannelConfig);
  }

  /// Record everything received from now on to [sink] as an .hsd file,
  /// starting with the current configuration (`hs_stream_to_hsd_file`).
  ///
  /// The sink is closed by [stopRecording] or [close].
  void startRecording(StreamSink<List<int>> sink) {
    if (_closed) throw StateError('Session is closed');
    if (_recording != null) throw StateError('Already recording');
    final writer = HsdWriter(sink);
    _parser.startRecording(writer);
    _recording = writer;
  }

  /// Stop recording and close the sink (`hs_close_hsd_file`).
  Future<void> stopRecording() async {
    final writer = _recording;
    if (writer == null) return;
    _recording = null;
    _parser.stopRecording();
    await writer.close();
  }

  /// Stop sampling and recording, and close the transport.
  Future<void> close() async {
    if (_closed) return;
    if (_sampling) {
      try {
        await stopSampling().timeout(const Duration(seconds: 1));
      } catch (e) {
        _log.fine('Could not stop sampling while closing: $e');
      }
    }
    await _shutdown();
  }

  Future<void> _shutdown() async {
    if (_closed) return;
    _closed = true;
    _sampling = false;
    _emit(_parser.close());
    await stopRecording();
    await _subscription.cancel();
    try {
      await transport.close();
    } catch (e) {
      _log.fine('Error closing transport: $e');
    }
    await _samples.close();
    await _events.close();
    if (!_done.isCompleted) _done.complete();
  }

  Future<void> _send(String command) {
    if (_closed) {
      return Future.error(StateError('Session is closed'));
    }
    return transport.write(ascii.encode(command));
  }

  void _onData(Uint8List data) {
    _rxBytes += data.length;
    _sinceRx
      ..reset()
      ..start();
    _emit(_parser.add(data));
  }

  void _emit(HsParseResult result) {
    if (_closed && _samples.isClosed) return;
    for (final block in result.blocks) {
      _samples.add(block);
    }
    for (final event in result.events) {
      _events.add(event);
    }
  }

  void _onError(Object error, StackTrace stack) {
    if (!_events.isClosed) _events.addError(error, stack);
  }

  void _onTransportDone() {
    if (!_closed) unawaited(_shutdown());
  }
}
