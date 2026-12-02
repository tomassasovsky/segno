// The bindings' methods keep the C names of the calls they make.
// ignore_for_file: non_constant_identifier_names

import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';
import 'package:segno_engine/src/ffi_strings.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart'
    as native;
import 'package:segno_engine/src/generated/segno_engine_bindings.dart'
    show le_midi, le_midi_event_cb, le_midi_event_cbFunction, le_midi_info;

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
}

/// A [MidiClient] bound to the engine library's MIDI capture.
MidiClient openNativeMidiClient() =>
    MidiClient(bindings: const NativeMidiBindings());

/// A thin, typed wrapper over the native `le_midi_*` capture seam.
///
/// Owns a single native MIDI handle (`le_midi`). `bindings` is the `le_midi_*`
/// surface: the composition root passes the native bindings, and tests pass
/// a fake.
///
/// [open] takes a Dart callback and owns the native callable that carries the
/// messages to it, from the open to the [close] or [dispose] that ends the
/// capture.
class MidiClient {
  /// Creates a [MidiClient], allocating the native MIDI handle.
  ///
  /// Throws a [MidiException] when the platform has no MIDI backend or the
  /// handle cannot be allocated.
  new({required this._bindings}) {
    _handle = _bindings.le_midi_create();
    if (_handle == nullptr) {
      throw const MidiException('failed to allocate native MIDI handle');
    }
  }

  /// Capacity of the enumeration buffer; ports beyond this are not reported
  /// (far more than any realistic host exposes).
  static const int _maxDevices = 64;

  final MidiBindings _bindings;
  late final Pointer<le_midi> _handle;
  NativeCallable<le_midi_event_cbFunction>? _callback;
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
    final previous = _callback;
    final callback = NativeCallable<le_midi_event_cbFunction>.listener(
      onMessage,
    );
    _callback = callback;
    final idPtr = id.toNativeUtf8();
    try {
      return _bindings.le_midi_open(
        _handle,
        idPtr.cast<Char>(),
        callback.nativeFunction,
      );
    } finally {
      calloc.free(idPtr);
      previous?.close();
    }
  }

  /// Stops capture and closes the open port. Idempotent (a no-op when nothing
  /// is open). After it returns the callback passed to [open] is not invoked
  /// again, not even for messages already queued for this isolate. Returns
  /// the native result code.
  int close() {
    _checkAlive();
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
    _bindings.le_midi_destroy(_handle);
    _releaseCallback();
  }

  void _releaseCallback() {
    _callback?.close();
    _callback = null;
  }

  /// Whether [dispose] has been called.
  @visibleForTesting
  bool get isDisposed => _disposed;
}
