/// How long a pedal is held before its Hold runs.
enum PedalHoldTime {
  /// 0.5 s.
  short(500),

  /// 0.8 s, the default.
  medium(800),

  /// 1.2 s.
  long(1200);

  new(this.milliseconds);

  /// The time stored as [milliseconds], or the nearest one offered. The
  /// default wins a tie, and stands for a time never stored (null).
  factory nearest(int? milliseconds) {
    if (milliseconds == null) return medium;
    int distance(PedalHoldTime time) =>
        (time.milliseconds - milliseconds).abs();
    return values.fold(
      medium,
      (best, time) => distance(time) < distance(best) ? time : best,
    );
  }

  /// The time in milliseconds, as it is stored.
  final int milliseconds;

  /// The time a pedal is held.
  Duration get duration => Duration(milliseconds: milliseconds);
}
