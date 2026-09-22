## 0.1.0

* Pure-Dart port of the hyperscanner_lib protocol: configuration commands,
  ASCII and binary sample framing with corrupt line resynchronisation,
  sample decoding, and `.hsd` reading and writing.
* `HyperscannerSession` for live devices: handshake, start/stop sampling,
  commands, recording.
* Serial transports: native (Linux, macOS, Windows) through a small C shim,
  and WebSerial in browsers. Other platforms can plug in a `SerialTransport`.
* Parity harness (`tool/parity`) comparing the Dart port with the C++ library.
