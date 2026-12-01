import 'dart:ffi';

import 'package:meta/meta.dart';
import 'package:midi_client/src/midi_types.dart';

/// An open MIDI capture the audio engine can read directly: the native
/// `le_midi*` a `MidiClient` owns.
///
/// Valid until that client is disposed. Closing or disposing the client
/// detaches the capture from an engine that has attached this address.
/// The engine's own handle type is a different Dart class around the same
/// address; [pointer] is the `le_midi*` to attach.
@immutable
class MidiCaptureHandle {
  /// Wraps the native capture [pointer].
  const new(this.pointer);

  /// The native `le_midi*`.
  final Pointer<le_midi> pointer;

  @override
  bool operator ==(Object other) =>
      other is MidiCaptureHandle && other.pointer == pointer;

  @override
  int get hashCode => pointer.address.hashCode;
}
