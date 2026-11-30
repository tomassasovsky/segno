import 'package:looper_repository/looper_repository.dart' show TrackState;
import 'package:segno/theme/looper_theme.dart' show LooperMeterState;

/// The meter appearance for a track in [state] that may be [muted]. Muted
/// wins over the underlying state.
LooperMeterState looperMeterStateOf(TrackState state, {required bool muted}) {
  if (muted) return LooperMeterState.muted;
  return switch (state) {
    TrackState.empty => LooperMeterState.empty,
    TrackState.recording => LooperMeterState.recording,
    TrackState.overdubbing => LooperMeterState.overdubbing,
    TrackState.playing => LooperMeterState.playing,
    TrackState.stopped => LooperMeterState.stopped,
  };
}
