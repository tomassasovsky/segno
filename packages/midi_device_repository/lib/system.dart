/// What the composition root constructs: the native MIDI client.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Kept apart from `midi_device_repository.dart`, so nothing else in the app
/// reaches the engine's MIDI capture.
library;

export 'package:segno_engine/segno_engine.dart' show openNativeMidiClient;
