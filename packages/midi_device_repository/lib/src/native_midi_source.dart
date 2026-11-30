import 'dart:async';

import 'package:midi_client/midi_client.dart';

/// The factory `MidiDeviceRepository` opens one native capture per device
/// with, kept deliberately separate from audio bootstrap so the MIDI
/// lifecycle is fully independent of the audio engine ("losing MIDI never
/// restarts audio").
///
/// Building a capture opens the native MIDI library; on a build/platform with
/// no MIDI backend (or a flavor where the native library is absent) it throws,
/// so this probes once and returns `null` rather than aborting launch — the
/// looper stays fully usable without MIDI and the page shows its empty state.
///
/// [onFailure] reports a probe that threw. The app wires that to its error
/// handler. This package does not.
MidiControllerSource Function()? nativeMidiCaptures({
  MidiControllerSource Function()? factory,
  void Function(Object error, StackTrace stackTrace)? onFailure,
}) {
  final create = factory ?? MidiControllerSource.new;
  try {
    unawaited(create().dispose());
    return create;
  } on Object catch (error, stackTrace) {
    onFailure?.call(error, stackTrace);
    return null;
  }
}
