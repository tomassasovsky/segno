import 'package:clock/clock.dart';

/// Keeps what quick presses asked for until the live value reads it back.
///
/// The live value lags a change, so a press inside that lag would step from
/// the value the press before it already left. While the live value is still
/// one the presses passed through, the next press steps from the last target.
class PendingStep<T> {
  /// How long a target stands in for a live value that has not caught up.
  static const Duration _pendingFor = Duration(seconds: 1);

  /// The last target, the values on the way to it, and a stopwatch running
  /// since it was asked for.
  ({T target, Set<T> passed, Stopwatch age})? _pending;

  ({T target, Set<T> passed, Stopwatch age})? _standing(T live) {
    final pending = _pending;
    return pending != null &&
            pending.passed.contains(live) &&
            pending.age.elapsed < _pendingFor
        ? pending
        : null;
  }

  /// What the next press steps from, with [live] in force.
  T from(T live) => _standing(live)?.target ?? live;

  /// Remembers that a press asked for [target] with [live] in force.
  void ask(T live, T target) => _pending = (
    target: target,
    passed: {...?_standing(live)?.passed, live, target},
    age: clock.stopwatch()..start(),
  );

  /// Forgets the presses: the value changed another way, or the last target
  /// was refused.
  void reset() => _pending = null;
}
