/// Why Listen did not start.
enum LibraryListenRefusal {
  /// The session has no preview, or it does not decode.
  unplayable,

  /// No audio device is running.
  noDevice,

  /// A performance capture is armed.
  performanceArmed,

  /// The preview before last is still being handed back.
  busy,
}
