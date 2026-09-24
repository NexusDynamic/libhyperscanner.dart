import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import 'byte_source.dart';
import 'hsd_file.dart';
import 'hsd_index.dart';
import 'hsd_requests.dart';
import 'hsd_wire.dart';
import 'hsd_worker_protocol.dart';
import 'wire_js.dart';

const bool isolatesSupported = false;

Future<HsdFile> openInIsolate(HsByteSourceSpec spec, HsdFileOptions options) =>
    throw UnsupportedError('Isolates are not supported on the web');

const bool webWorkersSupported = true;

/// Thrown when the worker script cannot be loaded or started, so the caller
/// can open the file in-process instead.
class WorkerUnavailable implements Exception {
  final String message;
  const WorkerUnavailable(this.message);
  @override
  String toString() => 'WorkerUnavailable: $message';
}

/// Open the blob of [spec] in a web worker running [url] (a script built
/// from `package:libhyperscanner/hsd_worker.dart`).
Future<HsdFile> openInWebWorker(
  HsBlobSourceSpec spec,
  HsdFileOptions options,
  String url,
) async {
  final web.Worker worker;
  try {
    worker = web.Worker(url.toJS);
  } catch (e) {
    throw WorkerUnavailable('$e');
  }
  final proxy = _HsdFileWorkerProxy(worker);
  // Indexing no longer shares the UI thread: larger pieces, longer slices.
  final workerOptions = options.copyWith(
    chunkBytes: options.chunkBytes < 1 << 20 ? 1 << 20 : options.chunkBytes,
    indexSlice: const Duration(milliseconds: 50),
  );
  final message = JSObject()
    ..['t'] = wOpen.toJS
    ..['b'] = wireToJs(encodeOptions(workerOptions))
    ..['blob'] = spec.blob as web.Blob;
  if (spec.name != null) message['name'] = spec.name!.toJS;
  worker.postMessage(message);
  await proxy._ready.future;
  return proxy;
}

class _HsdFileWorkerProxy implements HsdFile {
  final web.Worker _worker;
  final _decoder = HsdIndexDecoder();
  final _ready = Completer<void>();
  final _indexed = Completer<HsdIndex>();
  final _indexController = StreamController<HsdIndex>.broadcast();
  final _derivedController = StreamController<HsDerivedProgress>.broadcast();
  final Map<int, (Completer<Object?>, Object? Function(Object?))> _calls = {};
  int _nextId = 0;
  late HsdIndex _index;
  bool _closed = false;

  _HsdFileWorkerProxy(this._worker) {
    _worker.onmessage = _onMessage.toJS;
    _worker.onerror = _onError.toJS;
  }

  void _onError(web.Event e) {
    final message = e.isA<web.ErrorEvent>()
        ? (e as web.ErrorEvent).message
        : 'failed to load';
    e.preventDefault();
    if (!_ready.isCompleted) {
      // The script is missing or failed to start.
      _worker.terminate();
      _ready.completeError(WorkerUnavailable(message));
      return;
    }
    _fail('HsdFile worker error: $message');
  }

  void _onMessage(web.MessageEvent e) {
    final m = e.data as JSObject;
    final tag = (m['t'] as JSNumber).toDartInt;
    final body = wireFromJs(m['b']);
    switch (tag) {
      case wReady:
        _setIndex(_decoder.decode(_map(body)));
        _ready.complete();
      case wOpenError:
        _worker.terminate();
        _ready.completeError(StateError(body as String));
      case wIndex:
        _setIndex(_decoder.decode(_map(body)));
      case wDerived:
        if (!_derivedController.isClosed) {
          _derivedController.add(decodeDerivedProgress(_map(body)));
        }
      case wResult:
        final id = (m['id'] as JSNumber).toDartInt;
        final call = _calls.remove(id);
        if (call == null) return;
        final (completer, decode) = call;
        try {
          completer.complete(decode(body));
        } catch (e, s) {
          completer.completeError(e, s);
        }
      case wError:
        final id = (m['id'] as JSNumber).toDartInt;
        _calls.remove(id)?.$1.completeError(StateError(body as String));
    }
  }

  static Map<Object?, Object?> _map(Object? v) => v as Map<Object?, Object?>;

  void _setIndex(HsdIndex index) {
    _index = index;
    if (!_indexController.isClosed) _indexController.add(index);
    if (index.complete && !_indexed.isCompleted) _indexed.complete(index);
  }

  void _fail(String error) {
    for (final c in _calls.values) {
      c.$1.completeError(StateError(error));
    }
    _calls.clear();
  }

  Future<T> _call<T>(int tag, Object? body, T Function(Object? body) decode) {
    if (_closed) return Future.error(StateError('HsdFile is closed'));
    final id = _nextId++;
    final completer = Completer<Object?>();
    _calls[id] = (completer, decode);
    _worker.postMessage(
      JSObject()
        ..['t'] = tag.toJS
        ..['id'] = id.toJS
        ..['b'] = wireToJs(body),
    );
    return completer.future.then((v) => v as T);
  }

  @override
  HsdIndex get index => _index;

  @override
  Stream<HsdIndex> get onIndex => _indexController.stream;

  @override
  Future<HsdIndex> get indexed => _indexed.future;

  @override
  Stream<HsDerivedProgress> get onDerivedProgress => _derivedController.stream;

  @override
  Future<HsEnvelope> envelope(HsEnvelopeRequest request) => _call(
    wEnvelope,
    encodeEnvelopeRequest(request),
    (b) => decodeEnvelope(_map(b)),
  );

  @override
  Future<HsSignalWindow> read(HsReadRequest request) => _call(
    wRead,
    encodeReadRequest(request),
    (b) => decodeSignalWindow(_map(b)),
  );

  @override
  Future<void> close() async {
    if (_closed) return;
    await _call(
      wClose,
      null,
      (_) => null,
    ).timeout(const Duration(seconds: 2), onTimeout: () => null);
    _closed = true;
    _worker.terminate();
    _fail('HsdFile is closed');
    await _indexController.close();
    await _derivedController.close();
  }
}
