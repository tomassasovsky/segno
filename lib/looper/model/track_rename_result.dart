/// What became of a new track name.
enum TrackRenameResult {
  /// It is stored and shown.
  saved,

  /// It could not be stored; the track keeps the name it had.
  failed,

  /// The player cancelled it while it waited, or another session's names came
  /// in, so the track it was for is gone.
  dropped,
}
