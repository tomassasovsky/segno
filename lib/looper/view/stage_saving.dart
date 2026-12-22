import 'dart:math' as math;

/// How full the band's `SAVING` pill is drawn (SEG-242).
///
/// The recorder reports whole percents a few times a second, or all of them
/// at once on a short take. This follows the latest one as a critically
/// damped spring: the speed has no jumps, never goes backwards and never
/// passes [maxSpeed], so a save that is over at once still fills smoothly.
class SavingFill {
  /// Creates a [SavingFill], [shown] full.
  new([this.shown = 0]);

  /// The fastest it fills, in pills a second.
  static const double maxSpeed = 1.2;

  /// The spring's rate while the take is written: slow enough that the
  /// recorder's steps run into each other.
  static const double _following = 4;

  /// The rate once the take is saved, so the end does not drag.
  static const double _finishing = 9;

  /// This close to its target (under half a pixel) it is there.
  static const double _near = 0.002;

  /// The longest step integrated at once, in seconds.
  static const double _step = 1 / 240;

  /// How much of the pill is filled, `0..1`.
  double shown;

  double _speed = 0;

  /// Moves [seconds] towards [target], which never falls below [shown].
  void advance(
    double seconds, {
    required double target,
    required bool finishing,
  }) {
    final rate = finishing ? _finishing : _following;
    for (var left = seconds; left > 0 && shown < target; left -= _step) {
      final dt = math.min(left, _step);
      final pull = rate * rate * (target - shown) - 2 * rate * _speed;
      _speed = (_speed + pull * dt).clamp(0, maxSpeed);
      shown += _speed * dt;
      if (target - shown < _near) {
        shown = target;
        _speed = 0;
      }
    }
  }
}

/// Keeps `Recording saved` until the band's `SAVING` pill has filled and
/// gone (SEG-242).
///
/// `TracksView` hands it the notice and `StageRecTimer` says while the pill
/// is there. With no pill the notice shows at once.
class SavedNoticeHold {
  bool _pill = false;
  void Function()? _held;

  /// Says whether the pill is there; once it is not, a held notice shows.
  void setPill({required bool shown}) {
    _pill = shown;
    if (!shown) flush();
  }

  /// Runs [notice] now, or when the pill has gone.
  void show(void Function() notice) => _pill ? _held = notice : notice();

  /// Shows a held notice now, ahead of one that must not wait.
  void flush() {
    final held = _held;
    _held = null;
    held?.call();
  }
}
