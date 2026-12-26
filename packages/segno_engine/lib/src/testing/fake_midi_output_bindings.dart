// The overrides keep the C names of the calls they stand in for.
// ignore_for_file: non_constant_identifier_names

import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:segno_engine/src/ffi_strings.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart';
import 'package:segno_engine/src/midi_output_client.dart';

/// Stands in for the native `le_midi_out_*` calls behind a
/// [MidiOutputClient]. Each handle it creates has an address of its own.
class FakeMidiOutputBindings implements MidiOutputBindings {
  /// Creates [FakeMidiOutputBindings] listing [devices].
  new({this.devices = const [], this.createReturnsNull = false});

  static int _handles = 0;

  /// What the host lists. A test plugs and unplugs by replacing it.
  List<MidiOutputPort> devices;

  /// Whether the platform has no MIDI output.
  final bool createReturnsNull;

  /// What an open answers.
  int openResult = 0;

  final _connected = <int>{};

  /// Cuts every open port off, as unplugging its device does.
  void disconnect() => _connected.clear();

  /// The calls made, in order; an open carries its device id.
  final List<String> calls = [];

  @override
  Pointer<le_midi_out> le_midi_out_create() {
    calls.add('create');
    return createReturnsNull ? nullptr : Pointer.fromAddress(++_handles * 16);
  }

  @override
  void le_midi_out_destroy(Pointer<le_midi_out> m) => calls.add('destroy');

  @override
  int le_midi_out_enumerate(
    Pointer<le_midi_info> out,
    int max,
    Pointer<Int32> count,
  ) {
    count.value = devices.length;
    for (final (i, device) in devices.indexed) {
      writeNativeString((out + i).ref.id, device.id);
      writeNativeString((out + i).ref.name, device.name);
    }
    return 0;
  }

  @override
  int le_midi_out_open(Pointer<le_midi_out> m, Pointer<Char> id) {
    calls.add('open ${id.cast<Utf8>().toDartString()}');
    if (openResult == 0) _connected.add(m.address);
    return openResult;
  }

  @override
  int le_midi_out_close(Pointer<le_midi_out> m) {
    calls.add('close');
    return 0;
  }

  @override
  int le_midi_out_connected(Pointer<le_midi_out> m) =>
      _connected.contains(m.address) ? 1 : 0;
}
