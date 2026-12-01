/// Native USB MIDI input for Segno.
///
/// `MidiClient` enumerates and opens the operating system's MIDI input ports
/// and delivers their messages to a Dart callback. The caller supplies
/// `MidiBindings`: the composition root passes `NativeMidiBindings` from
/// `package:midi_client/native.dart`, and tests pass a fake. This library
/// does not implement a controller source.
library;

export 'src/midi_bindings.dart' show MidiBindings;
export 'src/midi_client_base.dart' show MidiClient, MidiException;
export 'src/midi_device.dart' show MidiDevice;
