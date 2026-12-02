/// What the composition root constructs: the native MIDI client and the
/// factory that probes for it and builds one capture per device.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Kept apart from `midi_device_repository.dart`, so nothing else in the app
/// reaches the engine's MIDI capture.
library;

export 'package:segno_engine/segno_engine.dart' show openNativeMidiClient;

export 'src/native_midi_source.dart' show nativeMidiCaptures;
