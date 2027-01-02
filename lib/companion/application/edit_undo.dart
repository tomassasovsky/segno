import 'package:companion_protocol/companion_protocol.dart' show CommandAnswer;
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:looper_repository/looper_repository.dart';

/// The pedals of a chain and its switch.
typedef ChainState = ({List<TrackEffect> entries, bool on});

/// Whether the chains, which [now] reads, are still as a change [left] them.
bool chainsStand(
  Map<FxAddress, ChainState> left,
  ChainState Function(FxAddress address) now,
) => left.entries.every((each) {
  final (:entries, :on) = now(each.key);
  final before = each.value;
  return on == before.on &&
      entries.length == before.entries.length &&
      entries.indexed.every((e) => _same(e.$2, before.entries[e.$1]));
});

// What their rack is called is left out: saving the sound names it.
bool _same(TrackEffect a, TrackEffect b) =>
    a.slotId == b.slotId &&
    a.effectiveEnabled == b.effectiveEnabled &&
    a.placement == b.placement &&
    a.channels == b.channels &&
    switch ((a, b)) {
      (final BuiltInEffect a, final BuiltInEffect b) =>
        // A knob that was turned and put back comes back rounded.
        a.params.indexed.every((p) => (p.$2 - b.params[p.$1]).abs() < .0005),
      (final PluginEffect a, final PluginEffect b) => mapEquals(
        a.paramValues,
        b.paramValues,
      ),
      _ => false,
    };

/// A change that can be taken back.
class EditStep {
  /// Creates an [EditStep] of the session [revision].
  const new({required this.revision, required this.stands, required this.back});

  /// The session it was made in.
  final int revision;

  /// Whether what it changed is still as it left it.
  final bool Function() stands;

  /// Takes it back.
  final Future<CommandAnswer> Function() back;
}

/// The changes that each device can still take back, by the keys it was given
/// for them.
class EditUndo {
  /// As many as one device keeps.
  static const _most = 40;

  final _steps = <String, Map<String, EditStep>>{};
  int _last = 0;

  /// Keeps [step] of [deviceId] and answers its key.
  String keep(String deviceId, EditStep step) {
    final steps = (_steps[deviceId] ??= {})
      // Those of another session cannot be taken back.
      ..removeWhere((_, old) => old.revision != step.revision);
    if (steps.length == _most) steps.remove(steps.keys.first);
    final key = 'edit-${++_last}';
    steps[key] = step;
    return key;
  }

  /// The step [key] of [deviceId], or null when it is not there.
  EditStep? find(String deviceId, String key) => _steps[deviceId]?[key];

  /// Drops the step [key] of [deviceId].
  void drop(String deviceId, String key) => _steps[deviceId]?.remove(key);
}
