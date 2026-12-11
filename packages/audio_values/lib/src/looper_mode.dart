/// The five looper modes.
///
/// A different axis from the interaction mode (record or mute: what a track
/// press does).
enum LooperMode {
  /// Every track runs on the one shared loop clock. The default.
  multi,

  /// Primary-track sync: other tracks record as whole multiples or divisions
  /// of the primary track's length.
  sync,

  /// Section sequencing: a Play starts one section at a time, and while
  /// another plays it waits for that section's next lap edge.
  song,

  /// A primary track that keeps playing beneath section tracks, which are
  /// started and stopped on the primary's grid.
  band,

  /// Independent per-track clocks: each track loops at its own length.
  free;

  /// The integer persisted for this mode.
  int get code => switch (this) {
    LooperMode.multi => 0,
    LooperMode.sync => 1,
    LooperMode.song => 2,
    LooperMode.band => 3,
    LooperMode.free => 4,
  };

  /// The mode for a persisted [code]. Unknown codes read as [multi].
  static LooperMode fromCode(int code) => switch (code) {
    0 => LooperMode.multi,
    1 => LooperMode.sync,
    2 => LooperMode.song,
    3 => LooperMode.band,
    4 => LooperMode.free,
    _ => LooperMode.multi,
  };
}
