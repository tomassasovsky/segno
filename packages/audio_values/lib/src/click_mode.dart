/// When the click (metronome) is audible.
enum ClickMode {
  /// Never audible (count-ins still run, silently).
  off,

  /// Audible while any track records or overdubs.
  rec,

  /// Audible only during the defining first-layer recording (including its
  /// count-in).
  recFirst,

  /// Audible whenever the transport plays or records.
  playRec;

  /// The integer persisted for this mode.
  int get code => switch (this) {
    ClickMode.off => 0,
    ClickMode.rec => 1,
    ClickMode.recFirst => 2,
    ClickMode.playRec => 3,
  };

  /// The mode for a persisted [code]. Unknown codes read as [off].
  static ClickMode fromCode(int code) => switch (code) {
    0 => ClickMode.off,
    1 => ClickMode.rec,
    2 => ClickMode.recFirst,
    3 => ClickMode.playRec,
    _ => ClickMode.off,
  };
}
