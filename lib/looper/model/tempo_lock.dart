import 'package:looper_repository/looper_repository.dart';

/// Whether the tempo takes no change now: an external clock owns it, or the
/// engine's tempo lock holds it (#1179's follow state).
///
/// The engine takes a locked tempo command and drops it later on the audio
/// thread, after the settings owner has published and saved it, so every
/// surface that changes the tempo asks this first.
bool tempoLocked(LooperState state) {
  if (state.transport.tempoSource == TempoSource.external) return true;
  return switch (state.tempoFollow) {
    TempoFollowState.free || TempoFollowState.retimes => false,
    TempoFollowState.noGrid ||
    TempoFollowState.noFollower ||
    TempoFollowState.busy => true,
  };
}
