# libhyperscanner

A cross-platform Dart library for the Hyperscanner acquisition device. It
reads the device configuration, decodes samples, reads and records `.hsd`
files, and talks to the device over a serial port on desktop, in the browser
(WebSerial), or through any transport an app provides (e.g. USB on Android).

The protocol is a pure-Dart port of
[hyperscanner_lib](https://gitlab.au.dk/tech_ear-eeg/hyperscanner_lib), so the
same code runs on every platform, including the web. The C++ library is kept
as a git submodule and used only to check that the two agree (see
[Parity with hyperscanner_lib](#parity-with-hyperscanner_lib)).

## Platforms

| Platform | Live device | `.hsd` files |
|---|---|---|
| Linux, macOS, Windows | Built-in native serial ports (a small C shim built by the package's build hook) | yes |
| Web: Chrome and Edge on desktop, Chrome on Android | Built-in WebSerial | yes (from bytes, e.g. a file picker) |
| Android and iOS apps | Provide a `SerialTransport`, e.g. backed by a USB serial plugin | yes |

On Android, a phone's browser can connect to the device directly: recent
Chrome for Android supports Web Serial for USB CDC devices. A native Android
app has to bring its own transport, because Android has no serial API.

## Usage

### Live device

```dart
import 'package:libhyperscanner/libhyperscanner.dart';

final provider = SerialPortProvider.platform();

// Desktop: the first port whose USB product string is "hyperscanner".
// Web: shows the browser's port chooser (call this from a click handler).
final port = await provider.requestPort(where: isHyperscannerPort);

final session = await HyperscannerSession.connect(await provider.open(port!));
print(session.config.enabledPorts.map((p) => '${p.portIdx}: ${p.dataType}'));

session.samples.listen((block) {
  // One block per port per chunk of received data.
  // block.data is row-major: sample i, channel c at i * channelCount + c.
  print('port ${block.portIdx}: ${block.length} samples');
});
session.events.listen(print); // config commands, device errors, corrupt samples

await session.startSampling();
session.startRecording(File('out.hsd').openWrite()); // any StreamSink<List<int>>
// ...
await session.close();
```

`connect` performs the same handshake as `hs_stream_serial_init`. It stops
sampling, switches the device to binary format (`DF0`), then requests the
device, channel, time and date configuration. Sessions hold no global state,
so several devices can be connected at once.

To use your own transport (Android USB, Bluetooth, TCP, a test double),
implement `SerialTransport`:

```dart
abstract interface class SerialTransport {
  Stream<Uint8List> get input;
  Future<void> write(List<int> data);
  Future<void> close();
}
```

### .hsd files

```dart
final data = await HsdReader.read(File('recording.hsd').openRead());
// Or on the web: HsdReader.readBytes(bytesFromFilePicker)
final eeg = data.ports[0]!;
print('${eeg.length} samples, first: ${eeg.row(0)}');
print('corrupt lines skipped: ${data.corruptSampleCount}');
```

For large files, `HsdReader.readIncremental` returns results as they are
decoded. `HsStreamParser` is the push-based parser underneath everything: feed
it bytes from any source and it returns the samples and events those bytes
complete.

### Large .hsd files

`HsdReader` decodes everything into memory: about 12 bytes per value, so a
500 MB recording needs several GB. `HsdFile` reads large files on demand
instead:

```dart
// Native: indexes in a background isolate. On the web, pass
// HsByteSourceSpec.blob(file) for a picked File; it is read in slices, in a
// web worker if HsdFile.webWorkerUrl is set (see below).
final file = await HsdFile.openInBackground(HsByteSourceSpec.path(path));
file.onIndex.listen((index) => print('${(index.progress * 100).round()}%'));

// Min/max per pixel column of 8 channels over the first minute.
final env = await file.envelope(HsEnvelopeRequest(
  channels: [for (var c = 0; c < 8; c++) HsChannelRef(0, c)],
  t0: 0, t1: 60, bins: 1200,
  derived: const HsDerivedSpec(highpass: 0.5, notch: 50),
));

// Full-resolution samples.
final window = await file.read(HsReadRequest(
  channels: [HsChannelRef(0, 0)], t0: 10, t1: 12,
));
```

Opening a file indexes it in one sequential pass (about 100 MB/s on a
desktop). The pass records where each chunk of about 1 MB starts, the
parser state there, and a summary pyramid per port: min, max, mean and
standard deviation over buckets of 64, 256, 1024… samples, about 20 MB per
GB of file. The file can be used while indexing runs.

A request that covers many samples per bin is answered from the pyramid
in about a millisecond, whatever its length. A shorter one decodes only
the chunks it covers, which stay in a bounded cache
(`HsdFileOptions.cacheBytes`). Filtered and re-referenced views
(`HsDerivedSpec`) read extra data on each side so the filters settle; for
zoomed-out views a filtered pyramid is built in the background
(`onDerivedProgress`), and `HsEnvelope.approximate` is set until it is
ready.

Browsers have no isolates, so on the web indexing and requests run on the
UI thread unless a web worker does them. Build one from
`package:libhyperscanner/hsd_worker.dart` (as in `tool/hsd_worker.dart`),
serve it with the app and tell `HsdFile` where it is:

```sh
dart compile js -O4 tool/hsd_worker.dart -o web/hsd_worker.js
```

```dart
HsdFile.webWorkerUrl = 'hsd_worker.js'; // relative to the page
```

`openInBackground` then sends the picked `File` to the worker (the file is
not copied) and returns a proxy. If the script cannot be loaded, the file
is opened on the calling thread instead. `tool/bench_hsd_file_web.dart`
measures both in a browser.

`HsdIndex.remaining` estimates the time left while indexing.

Timing follows the Python viewer: samples of a regular port are placed on
their own unwrapped 8-bit counter, and lost samples are filled by linear
interpolation (`HsdIndex.gaps`). Samples of irregular ports (events) are
kept in memory in `HsdIndex.irregular`.

### Examples

- `example/libhyperscanner_example.dart`: CLI to list ports, stream, record
  and summarise files.
- `example/lib/main.dart`: a minimal Flutter app for checking a live
  connection by hand on desktop and in Chrome.

## Architecture

```
lib/src/protocol/   pure Dart port of hyperscanner_lib
  config.dart       HsConfig: parse_cmd, reference port, sample length, to_json
  stream_parser.dart  framing (read_sample), decoding (parse_sample_raw),
                      corrupt counting and recording (hs_read_sample)
  hsd.dart          HsdReader / HsdWriter
lib/src/file/       .hsd files: HsdFile, indexing, background isolate and
                    web worker; views come from signal_core's engine
lib/src/compat.dart old Hs* names of the types that moved to signal_core
lib/src/session.dart  device handshake, start/stop, commands, recording
lib/src/serial.dart serial ports (package serial_transport: native and
                    WebSerial), isHyperscanner from the USB product string
tool/parity/        dev-only: builds the C++ library and compares with Dart
```

The format-agnostic parts (summary pyramids, the chunked reader behind
`HsdFile`, SOS filters, re-referencing, channel quality and byte sources)
live in `signal_core`, in the
[liblsl.dart](https://github.com/NexusDynamic/liblsl.dart) workspace, so
other formats (e.g. XDF) share them. They are re-exported here, also under
their old `Hs` names.

The main difference from the C++ library is that the parser is push-based. The
C++ pulls bytes with blocking reads, which WebSerial and Android USB APIs
cannot provide. Where the C++ would crash on malformed input (unknown error
codes, port indices 8 and 9, too many channel weights), the Dart port counts
the line as corrupt or logs a warning instead. Each of these places is marked
`C++:` in the source.

## Parity with hyperscanner_lib

`tool/parity` is a separate, unpublished package. Its build hook compiles the
vendored C++ library, and its tests decode every `.hsd` file (the upstream test
files plus any in `test/fixtures/`) with both implementations. They then
compare:
- the configuration
- the sample and reference indices
- the raw values, which must match exactly
- the scaled values
- the corrupt line counts

They also check that `.hsd` files recorded by Dart decode the same way in C++.

### Updating upstream

```sh
git submodule update --remote src/vendor/hyperscanner_lib
cd tool/parity && dart pub get && dart test
```

If a test fails, carry the upstream change into the matching Dart file. The
Dart files follow the structure of the C++ sources (`hs_config.cpp`,
`stream_interface.cpp`, `hs_sample.cpp`, `hyperscanner.cpp`). To add coverage,
drop more `.hsd` files into `test/fixtures/`.

## Development

```sh
dart test                            # VM, including native serial over socat ptys
dart test -p chrome                  # web (dart2js)
dart test -p chrome -c dart2wasm     # web (wasm)
```

The pty tests need `socat` and are skipped without it.

CI runs on GitLab (`.gitlab-ci.yml`) and on the GitHub mirror
(`.github/workflows/`, which also runs the VM tests on macOS and Windows).
A tag `vX.Y.Z` that matches `pubspec.yaml` publishes a release with its
`CHANGELOG.md` section on whichever of the two it is pushed to. GitHub can't
reach the `hyperscanner_lib` submodule, so the tests that need its recordings
are skipped there.

## License

GPL-3.0-or-later, the same as hyperscanner_lib, from which the protocol code is
ported. See [LICENSE](LICENSE).
