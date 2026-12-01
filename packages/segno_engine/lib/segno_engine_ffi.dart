/// Low-level FFI surface of the Segno engine.
///
/// Most consumers should depend on the typed `segno_engine.dart` API and its
/// value objects instead. This secondary entrypoint deliberately exposes the
/// generated bindings and the native fixed-size string helpers. The MIDI
/// capture client keeps its own copy of the `le_midi_*` surface and resolves
/// the same `package:segno_engine/segno_engine` code asset.
///
/// Importing this from another package is intentional and avoids reaching into
/// `segno_engine/src` (which would trip the `implementation_imports` lint).
library;

export 'src/ffi_strings.dart'
    show kNativeStringCapacity, readNativeString, writeNativeString;
export 'src/generated/segno_engine_bindings.dart';
