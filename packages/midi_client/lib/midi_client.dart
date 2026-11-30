/// Native USB MIDI input for Segno.
///
/// Wraps the `le_midi_*` capture seam (in `segno_engine`) behind a small typed
/// Dart API (`MidiClient` + `MidiDevice`) and adapts it to the controller
/// abstraction as a `MidiControllerSource` (implements `ControllerSource` from
/// `controller_source`), so an external MIDI controller can drive the looper.
library;

export 'package:controller_source/controller_source.dart';

export 'src/midi_client_base.dart' show MidiClient, MidiException;
export 'src/midi_controller_source.dart' show MidiControllerSource;
export 'src/midi_device.dart' show MidiDevice;
export 'src/midi_out_client.dart' show MidiOutClient;
