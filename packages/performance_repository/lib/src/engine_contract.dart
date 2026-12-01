import 'package:audio_values/audio_values.dart';
import 'package:performance_repository/src/models/capture_readings.dart';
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

/// The capture volume's space for an engine reading.
extension VolumeSpaceFromEngine on engine.VolumeSpace {
  /// The performance value.
  CaptureVolumeSpace get toRepo =>
      (totalBytes: totalBytes, freeBytes: freeBytes);
}

/// The offline render's progress for an engine poll.
extension RenderProgressFromEngine on engine.PerformanceRenderProgress {
  /// The performance value.
  StemRenderProgress get toRepo =>
      (done: done, progressPercent: progressPercent, failed: failed);
}

/// One track's render outcome for an engine one.
extension RenderTrackStatusFromEngine on engine.PerformanceRenderTrackStatus {
  /// The performance value.
  StemRenderStatus get toRepo => (channel: channel, succeeded: succeeded);
}

/// A manifest chain's effect entries (a JSON list, or null for none), each
/// checked by the engine's reader and kept in the engine's canonical form,
/// the form every chain in a performance manifest takes. Throws a
/// [FormatException] for an entry the engine rejects.
List<EffectSnapshot> effectsFromJson(Object? json) => [
  for (final e in (json as List<dynamic>? ?? const []))
    EffectSnapshot(
      engine.TrackEffect.fromJson(e as Map<String, dynamic>).toJson(),
    ),
];
