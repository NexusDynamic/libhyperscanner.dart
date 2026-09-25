/// The old names of the types that moved to `package:signal_core`.
library;

import 'package:signal_core/signal_core.dart';

typedef HsChannelRef = ChannelRef;
typedef HsDerivedSpec = DerivedSpec;
typedef HsEnvelopeRequest = EnvelopeRequest;
typedef HsEnvelope = Envelope;
typedef HsReadRequest = ReadRequest;
typedef HsSignalWindow = SignalWindow;
typedef HsDerivedProgress = DerivedProgress;
typedef HsStats = SignalStats;
typedef HsdPyramid = SummaryPyramid;
typedef HsLiveProcessor = LiveProcessor;
typedef HsChannelFlag = ChannelFlag;
typedef HsChannelQuality = ChannelQuality;
typedef HsQualityTracker = QualityTracker;
typedef HsByteSource = ByteSource;
typedef HsByteSourceSpec = ByteSourceSpec;
typedef HsPathSourceSpec = PathSourceSpec;
typedef HsBytesSourceSpec = BytesSourceSpec;
typedef HsBlobSourceSpec = BlobSourceSpec;

/// A channel's stream is its port in Hyperscanner terms.
extension HsChannelRefPort on ChannelRef {
  int get port => stream;
}
