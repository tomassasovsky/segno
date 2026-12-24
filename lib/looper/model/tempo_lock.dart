import 'package:looper_repository/looper_repository.dart';

/// Whether the tempo takes no change now: an external clock owns it, or the
/// engine's tempo lock holds it. Loops recorded with no tempo hold nothing: a
/// tempo set over them stays free until a take or an overdub uses it.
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

/// Whether the time signature takes no change now: the engine drops one
/// while a track holds a loop or a count-in runs, also when a new tempo would
/// retime the loops. A MIDI clock sets only the tempo, so the signature stays
/// free under it.
bool signatureLocked(LooperState state) =>
    state.tempoFollow != TempoFollowState.free;
