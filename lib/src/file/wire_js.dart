import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

/// Convert a value from hsd_wire.dart to JavaScript for postMessage.
/// Unlike `jsify`, typed lists stay typed arrays.
JSAny? wireToJs(Object? v) => switch (v) {
  null => null,
  Float32List() => v.toJS,
  Float64List() => v.toJS,
  String() => v.toJS,
  bool() => v.toJS,
  num() => v.toJS,
  List<Object?>() => [for (final x in v) wireToJs(x)].toJS,
  Map<Object?, Object?>() => _object(v),
  _ => throw ArgumentError('Cannot send ${v.runtimeType}'),
};

JSObject _object(Map<Object?, Object?> m) {
  final o = JSObject();
  for (final e in m.entries) {
    o[e.key as String] = wireToJs(e.value);
  }
  return o;
}

final JSObject _objectCtor = globalContext['Object'] as JSObject;

/// Convert a received message body back, the inverse of [wireToJs].
Object? wireFromJs(JSAny? v) {
  if (v == null) return null;
  if (v.isA<JSString>()) return (v as JSString).toDart;
  if (v.isA<JSNumber>()) return (v as JSNumber).toDartDouble;
  if (v.isA<JSBoolean>()) return (v as JSBoolean).toDart;
  if (v.isA<JSFloat32Array>()) return (v as JSFloat32Array).toDart;
  if (v.isA<JSFloat64Array>()) return (v as JSFloat64Array).toDart;
  if (v.isA<JSArray>()) {
    return [for (final x in (v as JSArray<JSAny?>).toDart) wireFromJs(x)];
  }
  final o = v as JSObject;
  final keys = _objectCtor.callMethod<JSArray<JSString>>('keys'.toJS, o);
  return {for (final k in keys.toDart) k.toDart: wireFromJs(o[k.toDart])};
}
