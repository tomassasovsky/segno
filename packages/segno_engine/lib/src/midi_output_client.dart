// The bindings' methods keep the C names of the calls they make.
// ignore_for_file: non_constant_identifier_names

import 'dart:async';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:segno_engine/src/clock_sync.dart';
import 'package:segno_engine/src/ffi_strings.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart'
    as native;
import 'package:segno_engine/src/generated/segno_engine_bindings.dart'
    show le_midi_info, le_midi_out;
import 'package:segno_engine/src/midi_client.dart' show MidiException;

/// A MIDI output port [MidiOutputClient.enumerate] reports. `id` re-selects
/// the same port across a replug. On ALSA, and for the DIN sockets, it is also
/// the id of the device's input; on CoreMIDI it is not.
typedef MidiOutputPort = ({String id, String name});

/// The `le_midi_out_*` calls [MidiOutputClient] makes, as one object a test
/// can replace.
abstract interface class MidiOutputBindings {
  /// `le_midi_out_create`.
  Pointer<le_midi_out> le_midi_out_create();

  /// `le_midi_out_destroy`.
  void le_midi_out_destroy(Pointer<le_midi_out> m);

  /// `le_midi_out_enumerate`.
  int le_midi_out_enumerate(
    Pointer<le_midi_info> out,
    int max,
    Pointer<Int32> count,
  );

  /// `le_midi_out_open`.
  int le_midi_out_open(Pointer<le_midi_out> m, Pointer<Char> id);

  /// `le_midi_out_close`.
  int le_midi_out_close(Pointer<le_midi_out> m);

  /// `le_midi_out_connected`.
  int le_midi_out_connected(Pointer<le_midi_out> m);
}

/// The [MidiOutputBindings] that call the engine library.
class NativeMidiOutputBindings implements MidiOutputBindings {
  /// Creates the bindings that call the engine's MIDI output symbols.
  const new();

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
  int le_midi_out_connected(Pointer<le_midi_out> m) =>
      native.le_midi_out_connected(m);
}

/// A [MidiOutputClient] bound to the engine library, listing its open port in
/// [outputs].
MidiOutputClient openNativeMidiOutputClient(OpenMidiOutputs outputs) =>
    MidiOutputClient(
      bindings: const NativeMidiOutputBindings(),
      outputs: outputs,
    );

/// The MIDI outputs open now, by device id: what the engine can be given to
/// send on (`ClockSync.attachMidiOutput`).
class OpenMidiOutputs {
  final _byDevice = <String, MidiOutputHandle>{};
  final _changes = StreamController<void>.broadcast(sync: true);

  /// The open outputs, by the device id each opened.
  Map<String, MidiOutputHandle> get byDevice => Map.unmodifiable(_byDevice);

  /// Fires after every open and before every close, synchronously inside the
  /// client's call, so a listener takes an output off the engine before it
  /// closes. A listener must not open, close or dispose a [MidiOutputClient].
  Stream<void> get changes => _changes.stream;

  void _opened(String deviceId, MidiOutputHandle handle) {
    _byDevice[deviceId] = handle;
    _changes.add(null);
  }

  void _closing(String deviceId, MidiOutputHandle handle) {
    // Another client may have opened the same device since.
    if (_byDevice[deviceId] != handle) return;
    _byDevice.remove(deviceId);
    _changes.add(null);
  }
}

/// A typed wrapper over one native MIDI output handle (`le_midi_out`). It
/// sends nothing itself: once attached, the engine's own thread is the
/// output's only writer.
///
/// All calls, and the engine's attach and detach, run on one isolate.
class MidiOutputClient {
  /// Creates a [MidiOutputClient], allocating the native handle.
  ///
  /// Throws a [MidiException] when the platform has no MIDI output.
  new({required this._bindings, required this._outputs}) {
    _handle = _bindings.le_midi_out_create();
    if (_handle == nullptr) {
      throw const MidiException('failed to allocate native MIDI output');
    }
  }

  static const int _maxDevices = 64;

  final MidiOutputBindings _bindings;
  final OpenMidiOutputs _outputs;
  late final Pointer<le_midi_out> _handle;
  String? _openId;
  bool _disposed = false;

  void _checkAlive() {
    if (_disposed) {
      throw const MidiException('MIDI output client has been disposed');
    }
  }

  /// The host's MIDI output ports; empty when there are none.
  List<MidiOutputPort> enumerate() {
    _checkAlive();
    final outPtr = calloc<le_midi_info>(_maxDevices);
    final countPtr = calloc<Int32>();
    try {
      final code = _bindings.le_midi_out_enumerate(
        outPtr,
        _maxDevices,
        countPtr,
      );
      if (code != 0) return const [];
      return [
        for (var i = 0; i < countPtr.value; i++)
          (
            id: readNativeString((outPtr + i).ref.id),
            name: readNativeString((outPtr + i).ref.name),
          ),
      ];
    } finally {
      calloc
        ..free(outPtr)
        ..free(countPtr);
    }
  }

  /// Opens the output whose id is [id], closing the one open before. Returns
  /// the native result code: `0` on success.
  int open(String id) {
    _checkAlive();
    _unlist();
    final idPtr = id.toNativeUtf8();
    try {
      final result = _bindings.le_midi_out_open(_handle, idPtr.cast<Char>());
      if (result == 0) {
        _openId = id;
        _outputs._opened(id, MidiOutputHandle(_handle));
      }
      return result;
    } finally {
      calloc.free(idPtr);
    }
  }

  /// Whether the open port still reaches its device. False after a replug,
  /// although [enumerate] lists the id again: it must then be opened again.
  bool get isConnected {
    _checkAlive();
    return _bindings.le_midi_out_connected(_handle) != 0;
  }

  /// Closes the open port. Idempotent.
  void close() {
    _checkAlive();
    _unlist();
    _bindings.le_midi_out_close(_handle);
  }

  /// Closes any open port and frees the native handle. Idempotent.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _unlist();
    _bindings.le_midi_out_destroy(_handle);
  }

  void _unlist() {
    final id = _openId;
    if (id == null) return;
    _openId = null;
    _outputs._closing(id, MidiOutputHandle(_handle));
  }
}
