import 'dart:async';

import 'package:looper_repository/src/engine_contract.dart';
import 'package:looper_repository/src/models/clock_sync.dart';
import 'package:segno_engine/segno_engine.dart'
    show ClockOutputConfig, ClockSync, OpenMidiOutputs;

/// Gives the engine the open MIDI outputs that are sent something, each on a
/// slot of its own.
///
/// An output keeps its slot, and its settings, while its device is away. The
/// engine keeps both through a stop and a reopen, so nothing is sent again.
class ClockOutputs {
  /// Creates [ClockOutputs] giving [_engine] the outputs [_open] lists.
  new({required this._engine, required this._open}) {
    _changes = _open.changes.listen((_) => _reconcile());
  }

  final ClockSync _engine;
  final OpenMidiOutputs _open;
  late final StreamSubscription<void> _changes;
  Map<String, ClockOutput> _wanted = const {};
  final _slots = <String, int>{};
  final _sent = <String, ClockOutput>{};
  final _attached = <String>{};

  /// Sets what each output is sent, by device id. One that is sent nothing is
  /// taken off the engine, as is one past the first [kMaxClockOutputs].
  void set(Map<String, ClockOutput> outputs) {
    _wanted = {
      for (final MapEntry(key: id, value: output) in outputs.entries)
        if (output.clock || output.thru) id: output,
    };
    _reconcile();
  }

  void _reconcile() {
    for (final id in [..._slots.keys]) {
      if (_wanted.containsKey(id)) continue;
      final slot = _slots.remove(id)!;
      _sent.remove(id);
      if (_attached.remove(id)) _engine.detachMidiOutput(slot);
      _engine.setClockOutput(slot, const ClockOutputConfig());
    }
    final open = _open.byDevice;
    for (final MapEntry(key: id, value: output) in _wanted.entries) {
      final slot = _slots[id] ?? _freeSlot();
      if (slot == null) continue;
      _slots[id] = slot;
      // Before the output is attached: it never sends what it is not to.
      if (_sent[id] != output &&
          _engine.setClockOutput(slot, output.toEngine).isOk) {
        _sent[id] = output;
      }
      final handle = open[id];
      if (handle == null) {
        if (_attached.remove(id)) _engine.detachMidiOutput(slot);
      } else if (!_attached.contains(id) &&
          _engine.attachMidiOutput(handle, slot: slot).isOk) {
        _attached.add(id);
      }
    }
  }

  int? _freeSlot() {
    for (var slot = 0; slot < kMaxClockOutputs; slot++) {
      if (!_slots.containsValue(slot)) return slot;
    }
    return null;
  }

  /// Stops following the open outputs.
  Future<void> dispose() => _changes.cancel();
}
