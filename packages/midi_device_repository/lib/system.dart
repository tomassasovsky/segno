/// What the composition root constructs: the native MIDI client.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Kept apart from `midi_device_repository.dart`, so a test that imports
/// the repository never links the engine's native library.
library;

export 'package:midi_client/native.dart' show openNativeMidiClient;
