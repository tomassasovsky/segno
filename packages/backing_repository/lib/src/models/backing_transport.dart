/// Whether the backing voice is stopped, playing or paused.
enum BackingTransport {
  /// Nothing sounds; the position is 0 after a Stop or an end.
  stopped,

  /// The loaded file sounds.
  playing,

  /// The position is held.
  paused,
}

/// What the latest end of a backing file did.
enum BackingEndEvent {
  /// No file has ended yet.
  none,

  /// End = Stop: stopped and rewound.
  stopped,

  /// End = Repeat: wrapped to frame 0.
  repeated,

  /// End = Next: continued into the staged file.
  advanced,

  /// End = Next with nothing staged (or no free return slot): stopped.
  nextMissing,
}
