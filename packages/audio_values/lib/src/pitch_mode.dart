/// What happens to a following track's pitch when a tempo change retimes it.
enum PitchMode {
  /// The pitch stays: the take is time-stretched to the new span.
  unchanged,

  /// The pitch moves with the tempo ratio: faster raises it.
  followsSpeed,
}
