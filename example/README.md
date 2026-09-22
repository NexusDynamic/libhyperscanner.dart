# libhyperscanner examples

- `libhyperscanner_example.dart`: command line example (desktop). From the
  package root:

  ```sh
  dart run example/libhyperscanner_example.dart list
  dart run example/libhyperscanner_example.dart stream /dev/ttyACM0 10
  dart run example/libhyperscanner_example.dart record out.hsd /dev/ttyACM0 10
  dart run example/libhyperscanner_example.dart read out.hsd
  ```

- `lib/main.dart`: a minimal Flutter app to check a live connection by hand,
  on desktop or in the browser through WebSerial:

  ```sh
  flutter run -d linux   # or macos, windows
  flutter run -d chrome  # WebSerial needs Chrome or Edge
  ```
