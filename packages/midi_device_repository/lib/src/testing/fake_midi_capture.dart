import 'dart:async';

import 'package:controller_source/controller_source.dart';
import 'package:midi_device_repository/src/midi_controller_source.dart';
import 'package:midi_device_repository/src/models/midi_device.dart';

/// A [MidiControllerSource] with no native code behind it.
///
/// [enumerate] lists what the `devices` callback returns, so several
/// captures built by one factory share one host. [open] succeeds unless
/// [openResult] says otherwise, and each successful open starts a new
/// [MidiInputSession] epoch, as the native capture does. Like the native
/// source, its streams deliver asynchronously and [open] throws once it is
/// disposed.
class FakeMidiCapture implements MidiControllerSource {
  /// Creates a capture over the host inputs [devices] lists.
  new({List<MidiDevice> Function()? devices})
    : _devices = devices ?? (() => const []);

  final List<MidiDevice> Function() _devices;
  final _inputs = StreamController<RawControllerInput>.broadcast();
  final _messages = StreamController<MidiInputMessage>.broadcast();
  var _epoch = 0;
  var _disposed = false;

  /// The native result [open] returns for a device id; `0` opens it.
  int Function(String id) openResult = (_) => 0;

  /// Every id [open] was called with, in order.
  final opened = <String>[];

  /// How many times [close] ran.
  int closes = 0;

  /// Cuts the open capture off, as unplugging its device does.
  void disconnect() => _connected = false;

  var _connected = false;

  @override
  bool get isConnected => session != null && _connected;

  @override
  MidiInputSession? session;

  @override
  Stream<RawControllerInput> get inputs => _inputs.stream;

  @override
  @override
  Stream<MidiInputMessage> get messages => _messages.stream;

  @override
  List<MidiDevice> enumerate() => _devices();

  @override
  int open(String id) {
    if (_disposed) throw StateError('MIDI source is disposed');
    close();
    opened.add(id);
    final result = openResult(id);
    if (result == 0) {
      session = MidiInputSession(id, ++_epoch);
      _connected = true;
    }
    return result;
  }

  @override
  int close() {
    if (session != null) closes++;
    session = null;
    return 0;
  }

  /// Delivers [input] as the open capture's next message.
  void send(RawControllerInput input, {int? timestampMicros}) {
    final capture = session;
    if (capture == null) throw StateError('MIDI capture is not open');
    _inputs.add(input);
    _messages.add(
      MidiInputMessage(capture, input, timestampMicros: timestampMicros),
    );
  }

  @override
  bool get isDisposed => _disposed;

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    session = null;
    await _inputs.close();
    await _messages.close();
  }
}
