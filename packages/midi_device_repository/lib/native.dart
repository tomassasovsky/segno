/// The native MIDI client for the composition root.
///
/// Kept apart from `midi_device_repository.dart`, so a test that imports
/// the repository never links the engine's native library.
library;

export 'package:midi_client/native.dart' show openNativeMidiClient;
