import 'package:looper_repository/looper_repository.dart';

/// What holds the tempo now (#1179's follow state).
///
/// The engine reports loops recorded with no tempo as having no bar grid,
/// but holds nothing for them: they take a first tempo and any signature, so
/// they read as free once no track records.
TempoFollowState tempoHold(LooperState state) {
  final noTempo =
      state.tempoFollow == TempoFollowState.noGrid &&
      state.transport.tempoSource == TempoSource.none &&
      !state.tracks.any((track) => track.isCapturing);
  return noTempo ? TempoFollowState.free : state.tempoFollow;
}

/// Whether the tempo takes no change now: an external clock owns it, or the
/// engine's tempo lock holds it ([tempoHold]).
///
/// The engine takes a locked tempo command and drops it later on the audio
/// thread, after the settings owner has published and saved it, so every
/// surface that changes the tempo asks this first.
bool tempoLocked(LooperState state) {
  if (state.transport.tempoSource == TempoSource.external) return true;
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
