import 'dart:async';

import 'package:midi_device_repository/src/midi_controller_source.dart';
import 'package:midi_device_repository/src/midi_outputs.dart';
import 'package:segno_engine/segno_engine.dart'
    show MidiClient, MidiOutputClient;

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
/// [client] builds the native handle for one capture. The caller constructs
/// it; this file does not allocate a [MidiClient].
///
/// [onFailure] reports a probe that threw. The app wires that to its error
/// handler. This package does not.
MidiControllerSource Function()? nativeMidiCaptures({
  required MidiClient Function() client,
  void Function(Object error, StackTrace stackTrace)? onFailure,
}) {
  MidiControllerSource create() => MidiControllerSource(client: client());
  try {
    unawaited(create().dispose());
    return create;
  } on Object catch (error, stackTrace) {
    onFailure?.call(error, stackTrace);
    return null;
  }
}

/// The MIDI outputs built on [client], or `null` where the platform has none:
/// [onFailure] is then given what it threw.
MidiOutputs? nativeMidiOutputs({
  required MidiOutputClient Function() client,
  void Function(Object error, StackTrace stackTrace)? onFailure,
}) {
  try {
    return MidiOutputs(newClient: client);
  } on Object catch (error, stackTrace) {
    onFailure?.call(error, stackTrace);
    return null;
  }
}
