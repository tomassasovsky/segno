/// What became of a new track name.
enum TrackRenameResult {
  /// It is stored and shown.
  saved,

  /// It could not be stored; the track keeps the name it had.
  failed,

  /// It was let go before it was stored: the player cancelled it, or another
  /// session's names came in, so the track it was for is gone.
  dropped,
}
