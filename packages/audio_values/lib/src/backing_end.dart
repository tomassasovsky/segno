/// What happens at the loaded backing file's last frame.
enum BackingEnd {
  /// Stop and rewind (the default).
  stop,

  /// Wrap to frame 0 with no gap.
  repeat,

  /// Continue into the staged file; stop when there is none.
  next,
}
