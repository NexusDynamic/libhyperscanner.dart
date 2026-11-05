# libhyperscanner changelog

## 0.7.1

- Dependency updates.

## 0.7.0

- Samples are kept as decoded instead of as 32-bit floats: `HsdFile` reads,
  its chunk columns, irregular port samples and the worker messages carry
  64-bit values, so channels wider than 24 bits keep their resolution.
  `HsdIrregularSamples.channels` is `List<List<double>>`.
- `HsdFileOptions.precision`: `SamplePrecision.compact` keeps 32-bit floats
  to save memory, when asked for. Envelopes stay 32-bit (they are drawn).
- Requires `signal_core` ^0.2.0.

## 0.6.0

- Use `serial_transport` from pub.dev

## 0.5.0

* The format-agnostic parts moved to `signal_core` (liblsl.dart workspace):
  summary pyramids, envelope and read requests, SOS filters, the live
  processor, channel quality, byte sources, and the chunk cache, filtered
  tiles and derived summaries behind `HsdFile` (`ChunkedSignalEngine`).
  They are re-exported, and the old names (`HsEnvelope`, `HsdPyramid`,
  `HsByteSource`, ...) remain as typedefs. `HsChannelRef` is `ChannelRef`,
  whose `port` is now `stream` (`port` remains as an extension).

## 0.4.1

* Filtered `read` and `envelope` requests keep their filtered data in tiles
  of 16384 samples (`HsdFileOptions.filteredCacheBytes`, 64 MB, 32 MB on
  the web) and filter the neighbouring tiles in the background, so a view
  that scrolls is not filtered again: about 25 ms to 8 ms per step for a
  filtered 10 s window of 38 channels.
* Building a filtered summary gives way to requests every few
  milliseconds, instead of making them wait for a whole block (seconds for
  a viewer that asks for several things at once). It also decodes each
  chunk once for all ports of a group instead of once per port.

## 0.4.0

* `HsdFile` on the web can index and read in a web worker (this frees up the
  main UI thread).
* Indexing now yields on every `HsdFileOptions.indexSlice` (12 ms on
  the web, 50 ms elsewhere) and reads one block ahead.
* `HsdIndex.remaining`: estimated time until indexing completes.
* `HsdIndex.events` and `gaps` snapshots no longer copy the lists.
* Added CI/CD pipeline

## 0.3.0

* `HsDerivedSpec.referenceOf`: re-reference to one channel or to the mean
  of a set (e.g. linked ears), for files and live data. `referenceTo` and
  `applyReference` do the work; `averageReference` uses them.
* `HsLiveProcessor`: causal referencing, filtering and mean trace for live
  data, processed block by block into a ring buffer, so redrawing a window
  no longer re-filters it.
* `HsQualityTracker`: flags channels whose line noise or amplitude is far
  above the median, or that are flat (the Python live viewer's bad-channel
  detection).
* `SosStreamFilter.reset` takes an optional channel.

## 0.2.0

* `HsdFile`: random access to large `.hsd` recordings without loading them
  into memory. One indexing pass records where each chunk of the file
  starts, how samples map to time (lost samples are interpolated), and a
  summary pyramid (min, max, mean, std) per port. Views of any length are
  answered from the pyramid or by decoding only the chunks they cover, with
  a bounded cache. `HsdFile.openInBackground` runs this in an isolate on
  native platforms.
* Derived views: average reference, high-pass and notch filters
  (zero-phase) and a mean trace, with background-built summaries for
  zoomed-out views.
* `HsByteSource`: file access by path (native), `Blob` (web) or bytes.
* DSP: `Sos` (Butterworth high-pass and notch design matching SciPy,
  `filtfilt`), `SosStreamFilter` for causal filtering of live data, and
  `averageReference`.
* `HsStreamParser` accepts an `HsSampleSink` to receive samples without
  building blocks, and no longer allocates a frame per sample.

## 0.1.0

* Pure-Dart port of the hyperscanner_lib protocol: configuration commands,
  ASCII and binary sample framing with corrupt line resynchronisation,
  sample decoding, and `.hsd` reading and writing.
* `HyperscannerSession` for live devices: handshake, start/stop sampling,
  commands, recording.
* Serial transports: native (Linux, macOS, Windows) through a small C shim,
  and WebSerial in browsers. Other platforms can plug in a `SerialTransport`.
* Parity harness (`tool/parity`) comparing the Dart port with the C++ library.
