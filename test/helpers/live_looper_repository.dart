import 'package:looper_repository/looper_repository.dart';

import 'fake_audio_engine.dart';

/// A looper repository with no engine behind it: the live meters and
/// playheads a foot stage's columns read stay at rest.
LooperRepository liveLooperRepository() =>
    LooperRepository(engine: FakeAudioEngine(), ticker: const Stream.empty());
