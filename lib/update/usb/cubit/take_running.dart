import 'package:looper_repository/looper_repository.dart';

/// Whether a take is recording, overdubbing, waiting to start or counting
/// in (D3): a package is not copied over one.
///
/// Read from the repository at the call. The bloc's snapshot is a poll
/// behind the engine, and a take that just started must still refuse.
class TakeRunning {
  /// Creates a [TakeRunning] over [_looper].
  new(this._looper);

  final LooperRepository _looper;

  /// Whether a take is in flight now.
  bool call() {
    final state = _looper.state;
    return state.transport.countingIn ||
        state.tracks.any(
          (track) =>
              track.isCapturing || track.pending || track.pendingLaunch != null,
        );
  }
}
