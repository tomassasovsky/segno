// The names are the C types and fields of the MIDI capture seam.
// ignore_for_file: camel_case_types, non_constant_identifier_names

import 'dart:ffi' as ffi;

/// Opaque MIDI capture handle (one open input port at a time).
final class le_midi extends ffi.Opaque;

/// Raw MIDI input callback: one Note On/Off, Control Change or Program Change
/// message. `status` carries the message type in its high nibble and the
/// channel in its low nibble; `data1`/`data2` are the two data bytes.
/// `ts_us` is a per-OS monotonic capture timestamp in microseconds.
///
/// Invoked off the OS MIDI thread. With Dart's `NativeCallable.listener` the
/// delivery is marshalled onto the isolate event loop, so the registered
/// function may run any Dart code.
typedef le_midi_event_cb =
    ffi.Pointer<ffi.NativeFunction<le_midi_event_cbFunction>>;

/// The C function a `le_midi_event_cb` points at.
typedef le_midi_event_cbFunction = ffi.Void Function(
  ffi.Uint8 status,
  ffi.Uint8 data1,
  ffi.Uint8 data2,
  ffi.Uint64 ts_us,
);

/// A MIDI input or output port discovered by the enumerate calls.
///
/// `id` is a per-OS stable token for re-selecting the same device across
/// replug: the CoreMIDI unique id on macOS, or the port name on ALSA and
/// WinMM. `name` is the human-readable label. `is_default` marks a
/// system-preferred port where the OS exposes one (always 0 on ALSA/WinMM).
final class le_midi_info extends ffi.Struct {
  /// Per-OS stable id, NUL-terminated.
  @ffi.Array.multi([256])
  external ffi.Array<ffi.Char> id;

  /// Human-readable label, NUL-terminated.
  @ffi.Array.multi([256])
  external ffi.Array<ffi.Char> name;

  /// 0/1
  @ffi.Int32()
  external int is_default;
}

/// Opaque MIDI output handle (one open output port at a time).
final class le_midi_out extends ffi.Opaque;
