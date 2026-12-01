// The MIDI overrides intentionally mirror the generated C symbol names.
// ignore_for_file: non_constant_identifier_names

import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:midi_client/midi_client.dart';
import 'package:midi_client/src/midi_types.dart';
import 'package:midi_client/src/native_string.dart';

/// A hardware-free stand-in for [MidiBindings], the `le_midi_*` surface that
/// [MidiClient] uses. Records call order in [calls] so dispose-ordering is
/// testable.
class FakeMidiBindings implements MidiBindings {
  /// Creates bindings that report [devices].
  new({
    List<MidiDevice> devices = const [],
    this.createReturnsNull = false,
    this.openResult = 0,
  }) : devices = List.of(devices);

  /// The devices [le_midi_enumerate] reports.
  List<MidiDevice> devices;

  /// When `true`, [le_midi_create] returns `nullptr` (allocation failure).
  bool createReturnsNull;

  /// The result code [le_midi_open] returns.
  int openResult;

  /// Ordered log of MIDI calls, e.g. `create`, `open`, `close`, `destroy`.
  final List<String> calls = [];

  /// The id passed to the most recent [le_midi_open].
  String? lastOpenedId;

  /// Calls the native callback passed to the most recent [le_midi_open], as
  /// the operating system's MIDI thread would: through its native function
  /// pointer. Null before the first open.
  void Function(int status, int data1, int data2, int timestampMicros)?
  lastOpenedCallback;

  /// The sentinel handle from [le_midi_create] (non-null when allocated).
  static final Pointer<le_midi> _handle = Pointer<le_midi>.fromAddress(0x4D);

  @override
  Pointer<le_midi> le_midi_create() {
    calls.add('create');
    return createReturnsNull ? nullptr : _handle;
  }

  @override
  void le_midi_destroy(Pointer<le_midi> m) {
    calls.add('destroy');
  }

  @override
  int le_midi_enumerate(
    Pointer<le_midi_info> out,
    int max,
    Pointer<Int32> count,
  ) {
    calls.add('enumerate');
    final n = devices.length < max ? devices.length : max;
    for (var i = 0; i < n; i++) {
      final device = devices[i];
      _writeNativeString((out + i).ref.id, device.id);
      _writeNativeString((out + i).ref.name, device.name);
      (out + i).ref.is_default = device.isDefault ? 1 : 0;
    }
    count.value = n;
    return 0;
  }

  @override
  int le_midi_open(Pointer<le_midi> m, Pointer<Char> id, le_midi_event_cb cb) {
    calls.add('open');
    lastOpenedId = id.cast<Utf8>().toDartString();
    lastOpenedCallback = cb.asFunction<void Function(int, int, int, int)>();
    return openResult;
  }

  @override
  int le_midi_close(Pointer<le_midi> m) {
    calls.add('close');
    return 0;
  }
}

/// Writes [value] as a NUL-terminated UTF-8 C string into [dst], the way the
/// native side fills `le_midi_info`. Truncates one code point at a time to
/// leave room for the terminator, so a multi-byte character is never split.
void _writeNativeString(Array<Char> dst, String value) {
  const maxBytes = kNativeStringCapacity - 1;
  final bytes = <int>[];
  for (final rune in value.runes) {
    final runeBytes = utf8.encode(String.fromCharCode(rune));
    if (bytes.length + runeBytes.length > maxBytes) break;
    bytes.addAll(runeBytes);
  }
  for (var i = 0; i < bytes.length; i++) {
    dst[i] = bytes[i];
  }
  dst[bytes.length] = 0;
}
