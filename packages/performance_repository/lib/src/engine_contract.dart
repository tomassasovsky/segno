import 'package:audio_values/audio_values.dart';
import 'package:performance_repository/src/models/perf_stop_reason.dart';
import 'package:segno_engine/segno_engine.dart' as engine;

// Maps the performance repository's values to the engine's and back. Not
// exported.

/// The performance audition start for an engine one.
extension AuditionStartFromEngine on engine.AuditionStart {
  /// The performance value.
  AuditionStart get toRepo => AuditionStart(
    result: result.toRepo,
    frames: frames,
    rate: rate,
    sourceRate: sourceRate,
    truncated: truncated,
    cancelled: cancelled,
  );
}

/// The performance engine result for an engine value.
extension EngineResultFromEngine on engine.EngineResult {
  /// The performance value.
  EngineResult get toRepo => EngineResult.values.byName(name);
}

/// The performance track state for an engine value.
extension TrackStateFromEngine on engine.TrackState {
  /// The performance value.
  TrackState get toRepo => TrackState.values.byName(name);
}

/// The performance perf stop reason for an engine value.
extension PerfStopReasonFromEngine on engine.PerfStopReason {
  /// The performance value.
  PerfStopReason get toRepo => PerfStopReason.values.byName(name);
}
