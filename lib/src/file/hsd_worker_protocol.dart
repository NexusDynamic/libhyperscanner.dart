// Message tags between an HsdFile web worker (lib/hsd_worker.dart) and its
// proxy (hsd_file_worker_web.dart). Each message is a JavaScript object
// {t: tag, id: call id, b: body, blob: the file (open only)}.

// From the worker.
const int wReady = 0;
const int wOpenError = 1;
const int wIndex = 2;
const int wDerived = 3;
const int wResult = 4;
const int wError = 5;

// To the worker.
const int wOpen = 10;
const int wEnvelope = 11;
const int wRead = 12;
const int wClose = 13;
