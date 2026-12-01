/// Native MIDI bindings for the bundled `segno_engine` library.
///
/// Import this from the composition root. The capture API
/// (`package:midi_client/midi_client.dart`) stays free of the native asset,
/// so tests inject `MidiBindings` and never link the library.
library;

import 'package:midi_client/src/midi_client_base.dart';
import 'package:midi_client/src/midi_out_client.dart';
import 'package:midi_client/src/native_midi_bindings.dart';

export 'src/native_midi_bindings.dart' show NativeMidiBindings;

/// A [MidiClient] bound to the engine's native MIDI library.
MidiClient openNativeMidiClient() =>
    MidiClient(bindings: const NativeMidiBindings());

/// A [MidiOutClient] bound to the engine's native MIDI library.
MidiOutClient openNativeMidiOutClient() =>
    MidiOutClient(bindings: const NativeMidiBindings());
