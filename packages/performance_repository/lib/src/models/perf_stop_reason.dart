/// Why a performance take stopped.
enum PerfStopReason {
  /// The take is running, or none has run.
  none,

  /// Stopped by a disarm.
  disarm,

  /// The audio device changed while armed.
  deviceChanged,

  /// A write failed; the sidecar says `disk_full`.
  writeFailed,

  /// The destination reached its reserve; every stream ends at the last
  /// whole frame it could hold.
  reserveReached,

  /// A capture ring overflowed because the storage fell behind; the take ends
  /// at the first frame it could not keep.
  slowStorage,

  /// Nothing happened for the idle stop time: no logged event and no input
  /// over the playing level. Everything recorded is kept.
  idle,

  /// The take reached its longest length, and every stream ends there.
  lengthLimit,
}
