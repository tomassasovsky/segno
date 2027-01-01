/// What the composition root constructs for the looper: the audio engine
/// every audio repository shares (the native one, or the mock flavor's), and
/// the engine snapshot the looper's poll hands the instrument repository, and
/// the list of open MIDI outputs the looper gives the engine.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which names no engine
/// type.
library;

export 'package:segno_engine/segno_engine.dart'
    show
        AudioDecoder,
        AudioEngine,
        EngineSnapshot,
        MockAudioEngine,
        NativeAudioEngine,
        OpenMidiOutputs;
