import 'dart:async';

import 'package:controller_source/controller_source.dart';
import 'package:meta/meta.dart';
import 'package:midi_device_repository/src/models/midi_device.dart';
import 'package:segno_engine/segno_engine.dart' show MidiClient;

/// Native musical MIDI capture of one device, owned and disposed by
/// `MidiDeviceRepository`, which keeps one per plugged-in device.
///
/// Complete messages are never debounced: doing so loses rapid releases and
/// halves of high-resolution controls. Each opened callback captures its own
/// device lifetime, so queued callbacks from a closed port cannot be relabeled.
///
/// This is the `ControllerSource` adapter. `MidiClient` only captures ports.
class MidiControllerSource implements ControllerSource {
  /// Creates native capture over [client]. The caller constructs the client.
  // The parameter stays `client`. An initializing formal would name it
  // `_client`, which callers outside this library cannot pass.
  // ignore: prefer_initializing_formals
  new({required MidiClient client}) : _client = client;

  final MidiClient _client;
  final _inputs = StreamController<RawControllerInput>.broadcast();
  final _messages = StreamController<MidiInputMessage>.broadcast();
  MidiInputSession? _session;
  var _epoch = 0;
  var _disposed = false;

  /// Currently opened capture lifetime, or null while closed/unavailable.
  MidiInputSession? get session => _session;

  @override
  Stream<RawControllerInput> get inputs => _inputs.stream;

  /// Complete messages with their capture-time device lifetime.
  Stream<MidiInputMessage> get messages => _messages.stream;

  /// Lists available host MIDI inputs.
  List<MidiDevice> enumerate() => [
    for (final port in _client.enumerate())
      MidiDevice(id: port.id, name: port.name, isDefault: port.isDefault),
  ];

  /// Opens a fresh lifetime, invalidating the previous callback synchronously.
  int open(String id) {
    if (_disposed) throw StateError('MIDI source is disposed');
    close();
    final capture = MidiInputSession(id, ++_epoch);
    _session = capture;
    final result = _client.open(
      id,
      (status, data1, data2, timestampMicros) =>
          _receive(capture, status, data1, data2, timestampMicros),
    );
    if (result != 0) close();
    return result;
  }

  /// Invalidates queued input before closing native capture. The client's
  /// close also drops callbacks already queued for Dart delivery.
  int close() {
    _session = null;
    return _client.close();
  }

  void _receive(
    MidiInputSession capture,
    int status,
    int data1,
    int data2,
    int timestampMicros,
  ) {
    // A closed or disposed capture has no session, so its callback stops here.
    if (_session != capture) return;
    final input = _parse(status, data1, data2);
    if (input == null) return;
    _inputs.add(input);
    _messages.add(
      MidiInputMessage(capture, input, timestampMicros: timestampMicros),
    );
  }

  static RawControllerInput? _parse(int status, int data1, int data2) {
    if (data1 < 0 || data1 > 127 || data2 < 0 || data2 > 127) return null;
    final (kind, value) = switch (status & 0xF0) {
      0x90 => (ControllerSourceKind.midiNote, data2),
      0x80 => (ControllerSourceKind.midiNote, 0),
      0xB0 => (ControllerSourceKind.midiCc, data2),
      0xC0 => (ControllerSourceKind.midiProgram, 127),
      _ => (null, 0),
    };
    if (kind == null) return null;
    return RawControllerInput(
      kind: kind,
      id: data1,
      value: value,
      midiChannel: status & 0x0F,
    );
  }

  /// Injects a message into the current opened capture lifetime.
  @visibleForTesting
  void pushForTest(int status, int data1, int data2, {int tsUs = 0}) {
    final capture = _session;
    if (capture != null) _receive(capture, status, data1, data2, tsUs);
  }

  /// Whether final disposal has completed native teardown.
  @visibleForTesting
  bool get isDisposed => _disposed;

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _session = null;
    _client
      ..close()
      ..dispose();
    await _inputs.close();
    await _messages.close();
  }
}
