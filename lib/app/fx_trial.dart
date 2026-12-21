import 'package:looper_repository/looper_repository.dart';

/// An effect or rack that plays live on a chain while the player decides
/// whether to add it (SEG-217), and how to take it out again.
///
/// Told apart from the rest of the chain by its slot identities, so whatever
/// else changes on the chain while it plays (a pedal press, a MIDI control)
/// stays when it goes.
final class FxTrial {
  /// A trial of the [added] slots. [replaced] is the rack they stand in for,
  /// when the trial is of a factory rack the chain already has.
  const new({required this.added, this.replaced = const []})
    : rackId = null,
      order = const [];

  /// A trial of the [added] slots inside the rack [rackId], whose own modules
  /// are the slots in [order].
  const new inRack({
    required this.added,
    required String this.rackId,
    required this.order,
  }) : replaced = const [];

  /// The slot identities the trial put on the chain.
  final Set<String> added;

  /// The entries the trial took the place of.
  final List<TrackEffect> replaced;

  /// The rack the trial plays inside, or null for one of its own group.
  final String? rackId;

  /// [rackId]'s own modules, in their order before the trial.
  final List<String> order;

  /// [chain] as it is without the trial; [chain] itself when the trial is not
  /// on it.
  List<TrackEffect> removeFrom(List<TrackEffect> chain) {
    bool isAdded(TrackEffect fx) => added.contains(fx.slotId);
    final at = chain.indexWhere(isAdded);
    if (at < 0) return chain;
    final rackId = this.rackId;
    if (rackId == null) {
      return [
        ...chain.sublist(0, at),
        ...replaced,
        ...chain.sublist(at).where((fx) => !isAdded(fx)),
      ];
    }
    var rest = chain;
    for (var i = at; i >= 0; i = rest.indexWhere(isAdded)) {
      rest = fxRemoveRange(rest, i, i + 1);
    }
    return fxOrderRackModules(rest, rackId, order);
  }
}
