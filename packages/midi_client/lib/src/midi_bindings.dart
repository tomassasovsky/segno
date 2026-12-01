// The methods keep the C names of the calls they make.
// ignore_for_file: non_constant_identifier_names

import 'dart:ffi';

import 'package:midi_client/src/midi_types.dart';

/// The `le_midi_*` calls `MidiClient` makes, as one object a test can
/// replace.
///
/// `NativeMidiBindings` forwards these to the bundled engine library.
abstract interface class MidiBindings {
  /// `le_midi_create`.
  Pointer<le_midi> le_midi_create();

  /// `le_midi_destroy`.
  void le_midi_destroy(Pointer<le_midi> m);

  /// `le_midi_enumerate`.
  int le_midi_enumerate(
    Pointer<le_midi_info> out,
    int max,
    Pointer<Int32> count,
  );

  /// `le_midi_open`.
  int le_midi_open(Pointer<le_midi> m, Pointer<Char> id, le_midi_event_cb cb);

  /// `le_midi_close`.
  int le_midi_close(Pointer<le_midi> m);
}
