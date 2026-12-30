/// When a track's own effects are heard on the inputs it records (SEG-125).
/// The recording itself stays clean. Settings and sessions save it by name.
enum MonitorThrough {
  /// Never: the inputs keep their normal sound.
  off,

  /// While the track is armed (selected in Record mode), waits to record or
  /// records.
  armed,

  /// While the track records or overdubs.
  recording,
}
