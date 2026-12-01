/// Native USB MIDI input and output for Segno.
///
/// `MidiClient` and `MidiOutClient` enumerate and open the operating system's
/// MIDI ports. The caller supplies `MidiBindings`: the composition root
/// passes `NativeMidiBindings` from `package:midi_client/native.dart`, and
/// tests pass a fake. This library does not implement a controller source.
library;

export 'src/midi_bindings.dart' show MidiBindings;
export 'src/midi_capture_handle.dart' show MidiCaptureHandle;
export 'src/midi_client_base.dart' show MidiClient, MidiException;
export 'src/midi_device.dart' show MidiDevice;
export 'src/midi_out_client.dart' show MidiOutClient;
export 'src/midi_types.dart'
    show
        le_midi,
        le_midi_event_cb,
        le_midi_event_cbFunction,
        le_midi_info,
        le_midi_out;
export 'src/native_string.dart' show readNativeString, writeNativeString;
