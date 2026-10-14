import 'dart:async';

import 'package:signal_core/signal_core.dart';

import 'hsd_file_worker_stub.dart'
    // First: dart2wasm also reports dart:isolate.
    if (dart.library.js_interop) 'hsd_file_worker_web.dart'
    if (dart.library.isolate) 'hsd_file_worker_io.dart'
    as worker;
import 'hsd_index.dart';
import 'hsd_indexer.dart';

const bool _isWeb = bool.fromEnvironment('dart.library.js_interop');

/// Settings for [HsdFile].
class HsdFileOptions {
  /// Size of the pieces the file is indexed and decoded in. Smaller pieces
  /// keep the UI responsive where indexing shares its thread (the web).
  final int chunkBytes;

  /// Memory budget for decoded chunks.
  final int cacheBytes;

  /// Finished derived summaries (filtered views) to keep.
  final int derivedCacheCount;

  /// How long indexing runs before giving other work on its thread a turn.
  /// Short where indexing shares the UI thread (the web without a worker).
  final Duration indexSlice;

  /// Memory budget for filtered data kept between requests, so a view that
  /// moves a little (scrolling) is not filtered again.
  final int filteredCacheBytes;

  /// How sample values are kept: as decoded (64-bit, the default), or as
  /// 32-bit floats to save memory.
  final SamplePrecision precision;

  const HsdFileOptions({
    this.chunkBytes = _isWeb ? 256 * 1024 : 1024 * 1024,
    this.cacheBytes = _isWeb ? 256 << 20 : 512 << 20,
    this.derivedCacheCount = 4,
    this.indexSlice = _isWeb
        ? const Duration(milliseconds: 12)
        : const Duration(milliseconds: 50),
    this.filteredCacheBytes = _isWeb ? 32 << 20 : 64 << 20,
    this.precision = SamplePrecision.exact,
  });

  HsdFileOptions copyWith({
    int? chunkBytes,
    int? cacheBytes,
    int? derivedCacheCount,
    Duration? indexSlice,
    int? filteredCacheBytes,
    SamplePrecision? precision,
  }) => HsdFileOptions(
    chunkBytes: chunkBytes ?? this.chunkBytes,
    cacheBytes: cacheBytes ?? this.cacheBytes,
    derivedCacheCount: derivedCacheCount ?? this.derivedCacheCount,
    indexSlice: indexSlice ?? this.indexSlice,
    filteredCacheBytes: filteredCacheBytes ?? this.filteredCacheBytes,
    precision: precision ?? this.precision,
  );
}

/// Random access to a large .hsd recording without loading it into memory.
///
/// Opening a file indexes it in one sequential pass: it notes where each
/// ~1 MB chunk starts, how samples map to time, and a summary pyramid
/// (min, max, mean and standard deviation over buckets of 64, 256, 1024…
/// samples) per port. Views are then answered from the pyramid, or by
/// decoding just the chunks they cover, which are kept in a bounded cache.
///
/// The file can be used while it is being indexed: [index] grows and
/// [onIndex] reports progress.
///
/// ```dart
/// final file = await HsdFile.openInBackground(ByteSourceSpec.path(path));
/// final env = await file.envelope(EnvelopeRequest(
///   channels: [for (var c = 0; c < 8; c++) ChannelRef(0, c)],
///   t0: 0, t1: 10, bins: 1000,
/// ));
/// ```
abstract interface class HsdFile {
  /// Open [source] and index it on the current isolate. Returns once the
  /// header and the first chunk have been read.
  static Future<HsdFile> open(
    ByteSource source, {
    HsdFileOptions options = const HsdFileOptions(),
  }) => LocalHsdFile.open(source, options: options);

  /// URL of a web worker script built from
  /// `package:libhyperscanner/hsd_worker.dart`, which [openInBackground]
  /// uses for blobs on the web. Without it (or if it fails to load) blobs
  /// are indexed on the calling thread.
  static String? webWorkerUrl;

  /// Open the source described by [spec] in the background where
  /// available, so indexing and decoding do not block the caller: a
  /// background isolate on native platforms, a web worker for blobs on the
  /// web (see [webWorkerUrl]). Otherwise this is the same as [open].
  static Future<HsdFile> openInBackground(
    ByteSourceSpec spec, {
    HsdFileOptions options = const HsdFileOptions(),
  }) async {
    final url = webWorkerUrl;
    if (spec is BlobSourceSpec && url != null && worker.webWorkersSupported) {
      try {
        return await worker.openInWebWorker(spec, options, url);
      } on worker.WorkerUnavailable {
        // Fall through to in-process.
      }
    }
    if (spec is BlobSourceSpec || !worker.isolatesSupported) {
      return open(spec.open(), options: options);
    }
    return worker.openInIsolate(spec, options);
  }

  /// What is known about the file so far.
  HsdIndex get index;

  /// Index snapshots while indexing runs; the last one is complete.
  Stream<HsdIndex> get onIndex;

  /// Completes with the full index.
  Future<HsdIndex> get indexed;

  /// Progress of derived summaries (filtered views) being built. Request
  /// the envelope again when one is done.
  Stream<DerivedProgress> get onDerivedProgress;

  /// The shape of some channels over a time range, for drawing.
  Future<Envelope> envelope(EnvelopeRequest request);

  /// Full-resolution samples of some channels over a time range.
  Future<SignalWindow> read(ReadRequest request);

  /// Stop indexing and release the file.
  Future<void> close();
}

/// [HsdFile] on the current isolate: indexes the file with an
/// [HsdIndexer] and answers views with a [ChunkedSignalEngine].
class LocalHsdFile extends ChunkedSignalEngine implements HsdFile {
  final HsdFileOptions options;
  final HsdIndexer _indexer;

  final _indexController = StreamController<HsdIndex>.broadcast();
  final _indexed = Completer<HsdIndex>();
  final _firstChunk = Completer<void>();
  final Stopwatch _sinceSnapshot = Stopwatch()..start();
  late HsdIndex _index;

  LocalHsdFile._(super.source, this.options)
    : _indexer = HsdIndexer(
        source,
        chunkBytes: options.chunkBytes,
        precision: options.precision,
      ),
      super(
        cacheBytes: options.cacheBytes,
        derivedCacheCount: options.derivedCacheCount,
        filteredCacheBytes: options.filteredCacheBytes,
        precision: options.precision,
      ) {
    _index = _indexer.snapshot();
  }

  static Future<LocalHsdFile> open(
    ByteSource source, {
    HsdFileOptions options = const HsdFileOptions(),
  }) async {
    final file = LocalHsdFile._(source, options);
    unawaited(file._run());
    await file._firstChunk.future;
    return file;
  }

  Future<void> _run() async {
    try {
      await _indexer.run(
        onChunk: _onChunk,
        cancelled: () => isClosed,
        yieldEvery: options.indexSlice,
      );
      if (isClosed) return;
      _index = _indexer.snapshot();
      _indexController.add(_index);
      if (!_firstChunk.isCompleted) _firstChunk.complete();
      _indexed.complete(_index);
    } catch (e, s) {
      if (!_firstChunk.isCompleted) _firstChunk.completeError(e, s);
      if (!_indexed.isCompleted) _indexed.completeError(e, s);
      _indexController.addError(e, s);
    }
  }

  void _onChunk() {
    if (!_firstChunk.isCompleted) {
      _index = _indexer.snapshot();
      _indexController.add(_index);
      _firstChunk.complete();
      _sinceSnapshot.reset();
      return;
    }
    if (_sinceSnapshot.elapsedMilliseconds >= 200 && !_indexer.complete) {
      _index = _indexer.snapshot();
      _indexController.add(_index);
      _sinceSnapshot.reset();
    }
  }

  /// The indexer, for tests and tools.
  HsdIndexer get indexer => _indexer;

  @override
  ChunkedSignalIndex get chunkIndex => _indexer;

  @override
  HsdIndex get index => _index;

  @override
  Stream<HsdIndex> get onIndex => _indexController.stream;

  @override
  Future<HsdIndex> get indexed => _indexed.future;

  @override
  Future<void> close() async {
    if (isClosed) return;
    await closeEngine();
    await source.close();
    await _indexController.close();
  }
}
