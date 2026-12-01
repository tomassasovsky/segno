/// What the composition root constructs for the backing player: the audio
/// decoder (the native one, or the mock flavor's), and the digest result its
/// asset store reads from the native storage IO (`storage_repository`'s
/// `system.dart`).
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which names no engine
/// type.
library;

export 'package:segno_engine/segno_engine.dart'
    show AudioDecoder, FileDigested, MockAudioDecoder, NativeAudioDecoder;
