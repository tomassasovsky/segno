// The methods keep the C names of the calls they make.
// ignore_for_file: non_constant_identifier_names

import 'dart:ffi';

import 'package:midi_client/src/midi_bindings.dart';
import 'package:midi_client/src/midi_types.dart';
import 'package:midi_client/src/native_midi_symbols.dart' as native;

/// The [MidiBindings] that call the bundled `segno_engine` library.
///
/// The symbols resolve through `@Native` and the code asset
/// `package:segno_engine/segno_engine`, the same asset the engine's build
/// hook publishes. This file is not imported by the capture API, so a test
/// that injects [MidiBindings] does not link the native library.
class NativeMidiBindings implements MidiBindings {
  /// Creates the bindings that call the engine's MIDI symbols.
  const new();

  @override
  Pointer<le_midi> le_midi_create() => native.le_midi_create();

  @override
  void le_midi_destroy(Pointer<le_midi> m) => native.le_midi_destroy(m);

  @override
  int le_midi_enumerate(
    Pointer<le_midi_info> out,
    int max,
    Pointer<Int32> count,
  ) => native.le_midi_enumerate(out, max, count);

  @override
  int le_midi_open(Pointer<le_midi> m, Pointer<Char> id, le_midi_event_cb cb) =>
      native.le_midi_open(m, id, cb);

  @override
  int le_midi_close(Pointer<le_midi> m) => native.le_midi_close(m);

  @override
  Pointer<le_midi_out> le_midi_out_create() => native.le_midi_out_create();

  @override
  void le_midi_out_destroy(Pointer<le_midi_out> m) =>
      native.le_midi_out_destroy(m);

  @override
  int le_midi_out_enumerate(
    Pointer<le_midi_info> out,
    int max,
    Pointer<Int32> count,
  ) => native.le_midi_out_enumerate(out, max, count);

  @override
  int le_midi_out_open(Pointer<le_midi_out> m, Pointer<Char> id) =>
      native.le_midi_out_open(m, id);

  @override
  int le_midi_out_close(Pointer<le_midi_out> m) => native.le_midi_out_close(m);

  @override
  int le_midi_out_send(Pointer<le_midi_out> m, Pointer<Uint8> data, int len) =>
      native.le_midi_out_send(m, data, len);
}
