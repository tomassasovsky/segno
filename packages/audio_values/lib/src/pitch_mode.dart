/// What happens to a following track's pitch when a tempo change retimes it.
enum PitchMode {
  /// The pitch stays: the take is time-stretched to the new span.
  unchanged(0),

  /// The pitch moves with the tempo ratio: faster raises it.
  followsSpeed(1);

  /// Creates a mode with its persisted [code].
  new(this.code);

  /// The integer persisted for this mode.
  final int code;

  /// The mode for a persisted [code]. Anything but `1` reads as [unchanged],
  /// the default.
  static PitchMode fromCode(int code) =>
      code == 1 ? PitchMode.followsSpeed : PitchMode.unchanged;
}
