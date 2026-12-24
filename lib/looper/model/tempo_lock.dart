import 'package:looper_repository/looper_repository.dart';

/// Whether an external clock sets the tempo: from when it is selected, also
/// before its first pulse.
bool clockOwnsTempo(LooperState state) =>
    state.transport.tempoSource == TempoSource.external ||
    state.transport.clock.state != ClockState.internal;

/// What holds the tempo now (#1179's follow state).
///
/// The engine answers "no bar grid" in two cases that are not about a grid:
/// during a take, which reads as busy here, and for loops recorded with no
/// tempo, which hold nothing: they take a first tempo and any signature.
TempoFollowState tempoHold(LooperState state) {
  if (state.tempoFollow != TempoFollowState.noGrid) return state.tempoFollow;
  if (state.tracks.any((track) => track.isCapturing)) {
    return TempoFollowState.busy;
  }
  return state.transport.tempoSource == TempoSource.none
      ? TempoFollowState.free
      : TempoFollowState.noGrid;
}

/// Whether the next tempo set is the last until every track is cleared:
/// loops recorded with no tempo take one, and hold it from then on. A control
/// that moves the tempo in steps stays off, so a first step can't fix a
/// tempo nobody chose; typing or tapping one works.
bool firstTempoStays(LooperState state) =>
    state.hasContent && state.transport.tempoSource == TempoSource.none;

/// Whether the tempo takes no change now: an external clock owns it, or the
/// engine's tempo lock holds it ([tempoHold]).
///
/// The engine takes a locked tempo command and drops it later on the audio
/// thread, after the settings owner has published and saved it, so every
/// surface that changes the tempo asks this first.
bool tempoLocked(LooperState state) {
  if (clockOwnsTempo(state)) return true;
  return switch (tempoHold(state)) {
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
    tempoHold(state) != TempoFollowState.free;
