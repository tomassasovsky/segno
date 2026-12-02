/// Test support for `segno_engine`: `FakeMidiBindings`, which stands in for
/// the native `le_midi_*` calls behind a `MidiClient`.
library;

export 'src/testing/fake_midi_bindings.dart' show FakeMidiBindings;
