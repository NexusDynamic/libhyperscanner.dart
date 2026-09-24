import 'dart:async';
import 'dart:isolate';

import 'byte_source.dart';
import 'hsd_file.dart';
import 'hsd_index.dart';
import 'hsd_requests.dart';

const bool webWorkersSupported = false;

Future<HsdFile> openInWebWorker(
  HsBlobSourceSpec spec,
  HsdFileOptions options,
  String url,
) => throw UnsupportedError('Web workers are only supported on the web');

/// Never thrown off the web.
class WorkerUnavailable implements Exception {}

const bool isolatesSupported = true;

/// Open an [HsdFile] in a new isolate and return a proxy for it.
Future<HsdFile> openInIsolate(
  HsByteSourceSpec spec,
  HsdFileOptions options,
) async {
  final fromWorker = ReceivePort();
  final exit = ReceivePort();
  final isolate = await Isolate.spawn(
    _workerMain,
    (fromWorker.sendPort, spec, options),
    debugName: 'HsdFile',
    onExit: exit.sendPort,
    onError: fromWorker.sendPort,
  );
  final proxy = _HsdFileProxy(isolate, fromWorker, exit);
  await proxy._ready.future;
  return proxy;
}

// Messages from the worker: (tag, ...).
const _tIndex = 0;
const _tResult = 1;
const _tError = 2;
const _tDerived = 3;
const _tReady = 4;
const _tSendPort = 5;
const _tOpenError = 6;

// Messages to the worker.
const _tEnvelope = 10;
const _tRead = 11;
const _tClose = 12;

Future<void> _workerMain(
  (SendPort, HsByteSourceSpec, HsdFileOptions) args,
) async {
  final (toMain, spec, options) = args;
  final inbox = ReceivePort();
  toMain.send((_tSendPort, inbox.sendPort));
  LocalHsdFile file;
  try {
    file = await LocalHsdFile.open(spec.open(), options: options);
  } catch (e) {
    toMain.send((_tOpenError, e.toString()));
    inbox.close();
    return;
  }
  file.onIndex.listen((index) => toMain.send((_tIndex, index)));
  file.onDerivedProgress.listen((p) => toMain.send((_tDerived, p)));
  toMain.send((_tReady, file.index));

  await for (final message in inbox) {
    final (int tag, int id, Object? request) = message as (int, int, Object?);
    switch (tag) {
      case _tEnvelope:
        file
            .envelope(request as HsEnvelopeRequest)
            .then(
              (r) => toMain.send((_tResult, id, r)),
              onError: (Object e) => toMain.send((_tError, id, e.toString())),
            );
      case _tRead:
        file
            .read(request as HsReadRequest)
            .then(
              (r) => toMain.send((_tResult, id, r)),
              onError: (Object e) => toMain.send((_tError, id, e.toString())),
            );
      case _tClose:
        await file.close();
        inbox.close();
        toMain.send((_tResult, id, null));
    }
  }
}

class _HsdFileProxy implements HsdFile {
  final Isolate _isolate;
  final ReceivePort _fromWorker;
  final ReceivePort _exit;
  SendPort? _toWorker;
  final _ready = Completer<void>();
  final _indexed = Completer<HsdIndex>();
  final _indexController = StreamController<HsdIndex>.broadcast();
  final _derivedController = StreamController<HsDerivedProgress>.broadcast();
  final Map<int, Completer<Object?>> _calls = {};
  int _nextId = 0;
  late HsdIndex _index;
  bool _closed = false;

  _HsdFileProxy(this._isolate, this._fromWorker, this._exit) {
    _fromWorker.listen(_onMessage);
    _exit.listen((_) => _fail('HsdFile isolate exited'));
  }

  void _onMessage(Object? message) {
    if (message is List) {
      // An uncaught error: [error, stack].
      _fail('HsdFile isolate error: ${message.first}');
      return;
    }
    final record = message as Record;
    switch (record) {
      case (_tSendPort, SendPort port):
        _toWorker = port;
      case (_tReady, HsdIndex index):
        _setIndex(index);
        _ready.complete();
      case (_tOpenError, String error):
        _ready.completeError(StateError(error));
      case (_tIndex, HsdIndex index):
        _setIndex(index);
      case (_tDerived, HsDerivedProgress p):
        _derivedController.add(p);
      case (_tResult, int id, Object? result):
        _calls.remove(id)?.complete(result);
      case (_tError, int id, String error):
        _calls.remove(id)?.completeError(StateError(error));
    }
  }

  void _setIndex(HsdIndex index) {
    _index = index;
    if (!_indexController.isClosed) _indexController.add(index);
    if (index.complete && !_indexed.isCompleted) _indexed.complete(index);
  }

  void _fail(String error) {
    if (!_ready.isCompleted) _ready.completeError(StateError(error));
    for (final c in _calls.values) {
      c.completeError(StateError(error));
    }
    _calls.clear();
    _fromWorker.close();
    _exit.close();
  }

  Future<Object?> _call(int tag, Object? request) {
    if (_closed) return Future.error(StateError('HsdFile is closed'));
    final id = _nextId++;
    final c = _calls[id] = Completer<Object?>();
    _toWorker!.send((tag, id, request));
    return c.future;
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
  Future<HsEnvelope> envelope(HsEnvelopeRequest request) async =>
      (await _call(_tEnvelope, request))! as HsEnvelope;

  @override
  Future<HsSignalWindow> read(HsReadRequest request) async =>
      (await _call(_tRead, request))! as HsSignalWindow;

  @override
  Future<void> close() async {
    if (_closed) return;
    await _call(
      _tClose,
      null,
    ).timeout(const Duration(seconds: 2), onTimeout: () => null);
    _closed = true;
    _isolate.kill();
    _fromWorker.close();
    _exit.close();
    await _indexController.close();
    await _derivedController.close();
  }
}
