import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:signal_core/signal_core.dart';

import 'package:web/web.dart' as web;

import 'hsd_file.dart';
import 'hsd_wire.dart';
import 'hsd_worker_protocol.dart';
import 'wire_js.dart';

/// Serve one [HsdFile] to the page that started this worker; see
/// `package:libhyperscanner/hsd_worker.dart`.
void runHsdWorker() {
  final scope = globalContext as web.DedicatedWorkerGlobalScope;
  LocalHsdFile? file;

  void post(int tag, {int? id, Object? body}) {
    final m = JSObject()..['t'] = tag.toJS;
    if (id != null) m['id'] = id.toJS;
    if (body != null) m['b'] = wireToJs(body);
    scope.postMessage(m);
  }

  Future<void> open(JSObject m) async {
    final options = decodeOptions(wireFromJs(m['b']) as Map<Object?, Object?>);
    final blob = m['blob'] as web.Blob;
    final name = (m['name'] as JSString?)?.toDart;
    final LocalHsdFile f;
    try {
      f = await LocalHsdFile.open(
        ByteSource.blob(blob, name: name),
        options: options,
      );
    } catch (e) {
      post(wOpenError, body: e.toString());
      return;
    }
    file = f;
    final encoder = HsdIndexEncoder(f.indexer.headerLines);
    post(wReady, body: encoder.encode(f.index));
    f.onIndex.listen((index) => post(wIndex, body: encoder.encode(index)));
    f.onDerivedProgress.listen(
      (p) => post(wDerived, body: encodeDerivedProgress(p)),
    );
  }

  void answer(int id, Future<Object?> Function() job) {
    job().then(
      (result) => post(wResult, id: id, body: result),
      onError: (Object e) => post(wError, id: id, body: e.toString()),
    );
  }

  scope.onmessage = (web.MessageEvent e) {
    final m = e.data as JSObject;
    final tag = (m['t'] as JSNumber).toDartInt;
    final id = (m['id'] as JSNumber?)?.toDartInt ?? -1;
    Map<Object?, Object?> body() => wireFromJs(m['b']) as Map<Object?, Object?>;
    switch (tag) {
      case wOpen:
        unawaited(open(m));
      case wEnvelope:
        answer(id, () async {
          final r = await file!.envelope(decodeEnvelopeRequest(body()));
          return encodeEnvelope(r);
        });
      case wRead:
        answer(id, () async {
          final r = await file!.read(decodeReadRequest(body()));
          return encodeSignalWindow(r);
        });
      case wClose:
        answer(id, () async {
          await file?.close();
          return null;
        });
    }
  }.toJS;
}
