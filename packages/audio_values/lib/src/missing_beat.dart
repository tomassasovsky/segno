/// Why a session's loops have no beat for Quantize to move notes to (SEG-306).
enum MissingBeat {
  /// Loops do not follow the tempo in this session.
  tempoSyncOff,

  /// Free mode: each track runs on its own length.
  free,

  /// Song mode: each section runs on its own length.
  song,
}
