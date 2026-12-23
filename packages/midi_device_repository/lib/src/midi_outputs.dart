import 'package:midi_device_repository/src/models/midi_output_device.dart';
import 'package:segno_engine/segno_engine.dart' show MidiOutputClient;

/// The host's MIDI outputs, one native client for each that is in use.
class MidiOutputs {
  /// Creates [MidiOutputs] building its clients with [_newClient]. One client
  /// that is never opened lists the outputs.
  new({required this._newClient}) : _scanner = _newClient();

  final MidiOutputClient Function() _newClient;
  final MidiOutputClient _scanner;
  final _open = <String, MidiOutputClient>{};

  /// Closes the outputs that are gone, were plugged in again since they were
  /// opened, or are not in [wanted]; opens those of
  /// [wanted] that are there, and returns every output plugged in. One that
  /// does not open is tried again on the next call.
  List<MidiOutputDevice> refresh(Set<String> wanted) {
    // Several ports under one id open as the first.
    final names = <String, String>{};
    for (final port in _scanner.enumerate()) {
      names.putIfAbsent(port.id, () => port.name);
    }
    for (final id in [..._open.keys]) {
      final client = _open[id]!;
      if (wanted.contains(id) && names.containsKey(id) && client.isConnected) {
        continue;
      }
      _open.remove(id);
      client.dispose();
    }
    for (final id in names.keys) {
      if (!wanted.contains(id) || _open.containsKey(id)) continue;
      final client = _newClient();
      if (client.open(id) == 0) {
        _open[id] = client;
      } else {
        client.dispose();
      }
    }
    return [
      for (final MapEntry(key: id, value: name) in names.entries)
        MidiOutputDevice(id: id, name: name, open: _open.containsKey(id)),
    ];
  }

  /// Closes every output.
  void dispose() {
    for (final client in _open.values) {
      client.dispose();
    }
    _open.clear();
    _scanner.dispose();
  }
}
