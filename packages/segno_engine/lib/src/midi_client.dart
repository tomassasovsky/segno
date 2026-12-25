// The bindings' methods keep the C names of the calls they make.
// ignore_for_file: non_constant_identifier_names

import 'dart:async';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';
import 'package:segno_engine/src/ffi_strings.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart'
    as native;
import 'package:segno_engine/src/generated/segno_engine_bindings.dart'
    show le_midi, le_midi_event_cb, le_midi_event_cbFunction, le_midi_info;
import 'package:segno_engine/src/instruments.dart' show MidiCaptureHandle;

/// A MIDI input port `MidiClient.enumerate` reports. `id` is the per-OS
/// stable token that re-selects the same device across replug (the CoreMIDI
/// unique id on macOS, the port name on ALSA and WinMM); `name` is the
/// human-readable label; `isDefault` marks a system-preferred input where the
/// OS exposes one (never on ALSA or WinMM).
typedef MidiInputPort = ({String id, String name, bool isDefault});

/// Thrown when the native MIDI handle cannot be allocated.
class MidiException implements Exception {
  /// Creates a [MidiException].
  const new(this.message);

  /// A human-readable description.
  final String message;

  @override
  String toString() => 'MidiException: $message';
}

/// The `le_midi_*` calls `MidiClient` makes, as one object a test can
/// replace.
///
/// [NativeMidiBindings] forwards these to the engine library.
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

  /// `le_midi_set_serial_port`.
  int le_midi_set_serial_port(Pointer<Char> path);

  /// `le_midi_connected`.
  int le_midi_connected(Pointer<le_midi> m);
}

/// The [MidiBindings] that call the engine library's generated `le_midi_*`
/// bindings.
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
  int le_midi_set_serial_port(Pointer<Char> path) =>
      native.le_midi_set_serial_port(path);

  @override
  int le_midi_connected(Pointer<le_midi> m) => native.le_midi_connected(m);
}

/// A [MidiClient] bound to the engine library's MIDI capture, recording its
/// open capture in [captures] when given. [serialPort] is as in [MidiClient].
MidiClient openNativeMidiClient({
  OpenMidiCaptures? captures,
  String? serialPort,
}) => MidiClient(
  bindings: const NativeMidiBindings(),
  captures: captures,
  serialPort: serialPort,
);

/// One open MIDI capture, as [OpenMidiCaptures] lists it.
@immutable
class OpenMidiCapture {
  /// Creates an [OpenMidiCapture].
  const new({required this.handle, required this.generation});

  /// The handle an engine attaches (`MidiInputSink.attachMidiInput`).
  final MidiCaptureHandle handle;

  /// Which open this is, counted across every device: a device closed and
  /// opened again has a new one, so a consumer knows to attach it again.
  final int generation;

  @override
  bool operator ==(Object other) =>
      other is OpenMidiCapture &&
      other.handle == handle &&
      other.generation == generation;

  @override
  int get hashCode => Object.hash(handle, generation);
}

/// The MIDI captures open now, by device id (#1197 D8).
///
/// Every [MidiClient] given this records here the port it opens and removes
/// it before the port closes, so an engine can attach the capture the
/// controls already read instead of opening a second one. [changes] fires
/// synchronously, inside the open or close, so a listener detaches a capture
/// before its client closes or frees it.
class OpenMidiCaptures {
  final _byDevice = <String, OpenMidiCapture>{};
  final _changes = StreamController<void>.broadcast(sync: true);
  var _generation = 0;

  /// The open captures, by the device id each opened.
  Map<String, OpenMidiCapture> get byDevice => Map.unmodifiable(_byDevice);

  /// Fires after every open and before every close, synchronously inside
  /// the client's call. A listener must not open, close or dispose a
  /// [MidiClient] from its callback: the nested event would be added while
  /// this one is still being delivered, which throws before the native
  /// close runs.
  Stream<void> get changes => _changes.stream;

  void _opened(String deviceId, MidiCaptureHandle handle) {
    _byDevice[deviceId] = OpenMidiCapture(
      handle: handle,
      generation: ++_generation,
    );
    _changes.add(null);
  }

  void _closing(String deviceId, MidiCaptureHandle handle) {
    // Another client may have opened the same device since.
    if (_byDevice[deviceId]?.handle != handle) return;
    _byDevice.remove(deviceId);
    _changes.add(null);
  }
}

/// A thin, typed wrapper over the native `le_midi_*` capture seam.
///
/// Owns a single native MIDI handle (`le_midi`). `bindings` is the `le_midi_*`
/// surface: the composition root passes the native bindings, and tests pass
/// a fake.
///
/// [open] takes a Dart callback and owns the native callable that carries the
/// messages to it, from the open to the [close] or [dispose] that ends the
/// capture.
///
/// With [OpenMidiCaptures], the open port is listed there from a successful
/// [open] until the [open], [close] or [dispose] that ends it.
class MidiClient {
  /// Creates a [MidiClient], allocating the native MIDI handle.
  ///
  /// [serialPort] is the device file of the serial port behind the console's
  /// DIN sockets. The engine library keeps it, so that its input is listed
  /// first by every client from here on, as "MIDI In". Null leaves what is set.
  ///
  /// Throws a [MidiException] when the platform has no MIDI backend or the
  /// handle cannot be allocated.
  new({required this._bindings, this._captures, String? serialPort}) {
    if (serialPort != null) {
      final path = serialPort.toNativeUtf8();
      _bindings.le_midi_set_serial_port(path.cast<Char>());
      calloc.free(path);
    }
    _handle = _bindings.le_midi_create();
    if (_handle == nullptr) {
      throw const MidiException('failed to allocate native MIDI handle');
    }
  }

  /// Capacity of the enumeration buffer; ports beyond this are not reported
  /// (far more than any realistic host exposes).
  static const int _maxDevices = 64;

  final MidiBindings _bindings;
  final OpenMidiCaptures? _captures;
  late final Pointer<le_midi> _handle;
  NativeCallable<le_midi_event_cbFunction>? _callback;
  String? _openId;
  bool _disposed = false;

  void _checkAlive() {
    if (_disposed) {
      throw const MidiException('MIDI client has been disposed');
    }
  }

  /// Enumerates the host's MIDI input ports.
  ///
  /// Returns an empty list when the platform has no backend or no ports. Safe
  /// to call while a device is open (the native side uses a transient handle).
  List<MidiInputPort> enumerate() {
    _checkAlive();
    final outPtr = calloc<le_midi_info>(_maxDevices);
    final countPtr = calloc<Int32>();
    try {
      final code = _bindings.le_midi_enumerate(outPtr, _maxDevices, countPtr);
      if (code != 0) return const [];
      final count = countPtr.value;
      return [
        for (var i = 0; i < count; i++)
          (
            id: readNativeString((outPtr + i).ref.id),
            name: readNativeString((outPtr + i).ref.name),
            isDefault: (outPtr + i).ref.is_default != 0,
          ),
      ];
    } finally {
      calloc
        ..free(outPtr)
        ..free(countPtr);
    }
  }

  /// Opens the input port whose id is [id], delivering each message to
  /// [onMessage] on this isolate's event loop: `status` carries the message
  /// type in its high nibble and the channel in its low nibble, `data1` and
  /// `data2` are the two data bytes, and `timestampMicros` is the operating
  /// system's monotonic capture time.
  ///
  /// Re-opening switches the device: the native side closes the previous
  /// port first, and the previous callback is released. Returns the native
  /// result code: `0` (LE_OK) on success, non-zero on failure (e.g. the port
  /// was not found or is in use).
  int open(
    String id,
    void Function(int status, int data1, int data2, int timestampMicros)
    onMessage,
  ) {
    _checkAlive();
    // The native open closes the current port first.
    _unlist();
    final previous = _callback;
    final callback = NativeCallable<le_midi_event_cbFunction>.listener(
      onMessage,
    );
    _callback = callback;
    final idPtr = id.toNativeUtf8();
    try {
      final result = _bindings.le_midi_open(
        _handle,
        idPtr.cast<Char>(),
        callback.nativeFunction,
      );
      if (result == 0) {
        _openId = id;
        _captures?._opened(id, MidiCaptureHandle(_handle));
      }
      return result;
    } finally {
      calloc.free(idPtr);
      previous?.close();
    }
  }

  /// Whether the open port still receives from its device. False after a
  /// replug, although [enumerate] lists the id again: it must then be opened
  /// again.
  bool get isConnected {
    _checkAlive();
    return _bindings.le_midi_connected(_handle) != 0;
  }

  /// Stops capture and closes the open port. Idempotent (a no-op when nothing
  /// is open). After it returns the callback passed to [open] is not invoked
  /// again, not even for messages already queued for this isolate. Returns
  /// the native result code.
  int close() {
    _checkAlive();
    _unlist();
    final result = _bindings.le_midi_close(_handle);
    // Native close joins the producer. Closing the listener closes its
    // receive port, dropping callbacks already queued for Dart delivery.
    _releaseCallback();
    return result;
  }

  /// Closes any open port and frees the native handle. Idempotent.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _unlist();
    _bindings.le_midi_destroy(_handle);
    _releaseCallback();
  }

  /// Removes the open port from [OpenMidiCaptures] before it closes.
  void _unlist() {
    final id = _openId;
    if (id == null) return;
    _openId = null;
    _captures?._closing(id, MidiCaptureHandle(_handle));
  }

  void _releaseCallback() {
    _callback?.close();
    _callback = null;
  }

  /// Whether [dispose] has been called.
  @visibleForTesting
  bool get isDisposed => _disposed;
}
