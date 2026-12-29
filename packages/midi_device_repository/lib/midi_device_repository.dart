/// Repository layer for Segno's MIDI inputs and outputs.
///
/// Captures every plugged-in MIDI input at once (one `MidiControllerSource`
/// per device), supervises hotplug, persists which controller the MIDI page
/// shows, and projects a `MidiConnection` stream for the presentation layer —
/// mirroring the `LooperRepository` seam for audio. Deliberately holds no
/// audio dependency, so losing a MIDI device can never restart audio.
///
/// `MidiControllerSource` is the controller adapter over the engine's
/// `MidiClient` capture; no library exports it. `nativeMidiCaptures`, which
/// names the engine's client, comes from
/// `package:midi_device_repository/system.dart`, so this library's API holds
/// no `segno_engine` type.
library;

export 'src/midi_device_repository.dart';
export 'src/models/midi_connection.dart';
export 'src/models/midi_device.dart';
export 'src/models/midi_output_device.dart';
