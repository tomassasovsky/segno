/// Keeps the screen of this device on.
abstract interface class ScreenClient {
  /// Keeps the screen on, or lets the system turn it off again. A system that
  /// refuses is no error: the screen then goes off as it always does.
  Future<void> keepAwake({required bool on});
}
