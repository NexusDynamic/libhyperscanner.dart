import 'dart:typed_data';

import 'byte_source_stub.dart'
    if (dart.library.io) 'byte_source_io.dart'
    if (dart.library.js_interop) 'byte_source_web.dart'
    as platform;

/// Random access to the bytes of a file, wherever they are: a path on
/// native platforms, a `Blob` (e.g. a picked `File`) on the web, or bytes
/// already in memory.
///
/// Used by [HsdFile] to read large recordings in pieces instead of all at
/// once.
abstract interface class HsByteSource {
  /// A name for display, e.g. the file name.
  String get name;

  /// Total number of bytes.
  int get length;

  /// Read up to [length] bytes starting at [offset]. Fewer bytes are
  /// returned only at the end of the source.
  Future<Uint8List> read(int offset, int length);

  /// Release the underlying file handle.
  Future<void> close();

  /// Bytes held in memory.
  factory HsByteSource.bytes(Uint8List bytes, {String name}) = _BytesByteSource;

  /// A file on disk. Native platforms only.
  factory HsByteSource.path(String path) => platform.openPath(path);

  /// A web `Blob` or `File` (from `package:web`), read with `Blob.slice`, so
  /// the file is never loaded as a whole. Web only.
  factory HsByteSource.blob(Object blob, {String? name}) =>
      platform.openBlob(blob, name);
}

/// How to open an [HsByteSource], in a form that can be sent to another
/// isolate (see [HsdFile.openInBackground]).
sealed class HsByteSourceSpec {
  const HsByteSourceSpec();

  /// A file on disk. Native platforms only.
  const factory HsByteSourceSpec.path(String path) = HsPathSourceSpec;

  /// Bytes held in memory.
  const factory HsByteSourceSpec.bytes(Uint8List bytes, {String name}) =
      HsBytesSourceSpec;

  /// A web `Blob` or `File`. It cannot be sent to another isolate, so it is
  /// always read in-process. Web only.
  const factory HsByteSourceSpec.blob(Object blob, {String? name}) =
      HsBlobSourceSpec;

  /// Open the source.
  HsByteSource open();
}

final class HsPathSourceSpec extends HsByteSourceSpec {
  final String path;
  const HsPathSourceSpec(this.path);
  @override
  HsByteSource open() => HsByteSource.path(path);
}

final class HsBytesSourceSpec extends HsByteSourceSpec {
  final Uint8List bytes;
  final String name;
  const HsBytesSourceSpec(this.bytes, {this.name = 'bytes'});
  @override
  HsByteSource open() => HsByteSource.bytes(bytes, name: name);
}

final class HsBlobSourceSpec extends HsByteSourceSpec {
  final Object blob;
  final String? name;
  const HsBlobSourceSpec(this.blob, {this.name});
  @override
  HsByteSource open() => HsByteSource.blob(blob, name: name);
}

class _BytesByteSource implements HsByteSource {
  final Uint8List _bytes;
  @override
  final String name;

  _BytesByteSource(this._bytes, {this.name = 'bytes'});

  @override
  int get length => _bytes.length;

  @override
  Future<Uint8List> read(int offset, int length) async {
    final end = (offset + length).clamp(offset, _bytes.length);
    return Uint8List.sublistView(_bytes, offset, end);
  }

  @override
  Future<void> close() async {}
}
