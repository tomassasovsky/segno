/// Test support for `segno_engine`: `FakeMidiBindings` and
/// `FakeMidiOutputBindings`, which stand in for the native calls behind a
/// `MidiClient` and a `MidiOutputClient`, and `CopiedHolds`, the holds of an
/// engine without the native library, with the `RecordedImage`s it can hold.
library;

export 'src/testing/copied_holds.dart' show CopiedHolds, RecordedImage;
export 'src/testing/fake_midi_bindings.dart' show FakeMidiBindings;
export 'src/testing/fake_midi_output_bindings.dart' show FakeMidiOutputBindings;
