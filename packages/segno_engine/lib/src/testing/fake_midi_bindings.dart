// The MIDI overrides intentionally mirror the generated C symbol names.
// ignore_for_file: non_constant_identifier_names

import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:segno_engine/src/ffi_strings.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart'
    show le_midi, le_midi_event_cb, le_midi_info;
import 'package:segno_engine/src/midi_client.dart';

/// A hardware-free stand-in for [MidiBindings], the `le_midi_*` surface that
/// [MidiClient] uses. Records call order in [calls] so dispose-ordering is
/// testable.
class FakeMidiBindings implements MidiBindings {
  /// Creates bindings that report [devices].
  new({
    List<MidiInputPort> devices = const [],
    this.createReturnsNull = false,
    this.openResult = 0,
    this.enumerateResult = 0,
    this.closeResult = 0,
  }) : devices = List.of(devices);

  /// The devices [le_midi_enumerate] reports.
  List<MidiInputPort> devices;

  /// When `true`, [le_midi_create] returns `nullptr` (allocation failure).
  bool createReturnsNull;

  /// The result code [le_midi_open] returns.
  int openResult;

  /// The result code [le_midi_enumerate] returns. It fills the ports and the
  /// count whatever the code, so a caller that reads them on a failure is
  /// seen to.
  int enumerateResult;

  /// The result code [le_midi_close] returns.
  int closeResult;

  /// The path passed to the most recent [le_midi_set_serial_port].
  String? serialPort;

  /// Whether the open port still receives from its device. An open sets it;
  /// a test clears it to unplug the device.
  bool connected = false;

  /// Ordered log of MIDI calls, e.g. `create`, `open`, `close`, `destroy`.
  final List<String> calls = [];

  /// The id passed to the most recent [le_midi_open].
  String? lastOpenedId;

  /// Calls the native callback passed to the most recent [le_midi_open], as
  /// the operating system's MIDI thread would: through its native function
  /// pointer. Null before the first open.
  void Function(int status, int data1, int data2, int timestampMicros)?
  lastOpenedCallback;

  static var _created = 0;

  /// The sentinel handle [le_midi_create] returns, one per bindings object,
  /// so clients built on different bindings hold different captures.
  final Pointer<le_midi> handle = Pointer<le_midi>.fromAddress(
    0x4D + 0x10 * _created++,
  );

  @override
  Pointer<le_midi> le_midi_create() {
    calls.add('create');
    return createReturnsNull ? nullptr : handle;
  }

  @override
  int le_midi_set_serial_port(Pointer<Char> path) {
    calls.add('serial port');
    serialPort = path.cast<Utf8>().toDartString();
    return 0;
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
      writeNativeString((out + i).ref.id, device.id);
      writeNativeString((out + i).ref.name, device.name);
      (out + i).ref.is_default = device.isDefault ? 1 : 0;
    }
    count.value = n;
    return enumerateResult;
  }

  @override
  int le_midi_open(Pointer<le_midi> m, Pointer<Char> id, le_midi_event_cb cb) {
    calls.add('open');
    lastOpenedId = id.cast<Utf8>().toDartString();
    lastOpenedCallback = cb.asFunction<void Function(int, int, int, int)>();
    connected = openResult == 0;
    return openResult;
  }

  @override
  int le_midi_close(Pointer<le_midi> m) {
    calls.add('close');
    connected = false;
    return closeResult;
  }

  @override
  int le_midi_connected(Pointer<le_midi> m) => connected ? 1 : 0;
}
