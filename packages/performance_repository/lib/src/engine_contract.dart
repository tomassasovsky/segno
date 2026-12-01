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
  EngineResult get toRepo => switch (this) {
    engine.EngineResult.ok => EngineResult.ok,
    engine.EngineResult.invalid => EngineResult.invalid,
    engine.EngineResult.alreadyRunning => EngineResult.alreadyRunning,
    engine.EngineResult.notRunning => EngineResult.notRunning,
    engine.EngineResult.device => EngineResult.device,
    engine.EngineResult.unsupported => EngineResult.unsupported,
    engine.EngineResult.capacity => EngineResult.capacity,
    engine.EngineResult.modeMismatch => EngineResult.modeMismatch,
    engine.EngineResult.notReady => EngineResult.notReady,
    engine.EngineResult.reversed => EngineResult.reversed,
    engine.EngineResult.transformed => EngineResult.transformed,
    engine.EngineResult.tooLong => EngineResult.tooLong,
    engine.EngineResult.noCommonCycle => EngineResult.noCommonCycle,
    engine.EngineResult.tracksChanged => EngineResult.tracksChanged,
    engine.EngineResult.noInstrument => EngineResult.noInstrument,
    engine.EngineResult.unknownPatch => EngineResult.unknownPatch,
    engine.EngineResult.wouldClear => EngineResult.wouldClear,
  };
}

/// The performance track state for an engine value.
extension TrackStateFromEngine on engine.TrackState {
  /// The performance value.
  TrackState get toRepo => switch (this) {
    engine.TrackState.empty => TrackState.empty,
    engine.TrackState.recording => TrackState.recording,
    engine.TrackState.overdubbing => TrackState.overdubbing,
    engine.TrackState.playing => TrackState.playing,
    engine.TrackState.stopped => TrackState.stopped,
  };
}

/// The performance perf stop reason for an engine value.
extension PerfStopReasonFromEngine on engine.PerfStopReason {
  /// The performance value.
  PerfStopReason get toRepo => switch (this) {
    engine.PerfStopReason.none => PerfStopReason.none,
    engine.PerfStopReason.disarm => PerfStopReason.disarm,
    engine.PerfStopReason.deviceChanged => PerfStopReason.deviceChanged,
    engine.PerfStopReason.writeFailed => PerfStopReason.writeFailed,
    engine.PerfStopReason.reserveReached => PerfStopReason.reserveReached,
    engine.PerfStopReason.slowStorage => PerfStopReason.slowStorage,
    engine.PerfStopReason.idle => PerfStopReason.idle,
    engine.PerfStopReason.lengthLimit => PerfStopReason.lengthLimit,
  };
}
