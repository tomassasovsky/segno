import 'package:audio_values/audio_values.dart';
import 'package:segno_engine/segno_engine.dart' as engine;
import 'package:session_repository/src/models/audition_state.dart';

// Maps the session repository's values to the engine's and back. Not
// exported.

/// The session's audition start for an engine one.
extension AuditionStartFromEngine on engine.AuditionStart {
  /// The session value.
  AuditionStart get toRepo => AuditionStart(
    result: result.toRepo,
    frames: frames,
    rate: rate,
    sourceRate: sourceRate,
    truncated: truncated,
    cancelled: cancelled,
  );
}

/// The session's audition state for an engine one.
extension AuditionStateFromEngine on engine.AuditionState {
  /// The session value.
  AuditionState get toRepo => AuditionState(
    epoch: epoch,
    frames: frames,
    position: position,
    outputs: outputs,
  );
}

/// The engine's history entry for this value.
extension HistoryEntryEngine on HistoryEntry {
  /// The engine value.
  engine.HistoryEntry get toEngine =>
      engine.HistoryEntry(kind.toEngine, skipped: skipped, start: start);
}

/// The session's history entry for an engine one.
extension HistoryEntryFromEngine on engine.HistoryEntry {
  /// The session value.
  HistoryEntry get toRepo =>
      HistoryEntry(kind.toRepo, skipped: skipped, start: start);
}

/// The engine's track history for this value, and the engine's checks of it.
extension TrackHistoryEngine on TrackHistory {
  /// The engine value.
  engine.TrackHistory get toEngine => engine.TrackHistory([
    for (final entry in entries) entry.toEngine,
  ], undoCount: undoCount);

  /// Why the engine could not hold this history, or null when it can
  /// (`engine.TrackHistory.malformation`).
  String? get malformation => toEngine.malformation;

  /// Why the engine could not take images of [lengths] for this history, or
  /// null when it can (`engine.TrackHistory.lengthMalformation`).
  String? lengthMalformation(List<int> lengths) =>
      toEngine.lengthMalformation(lengths);
}

/// The session's track history for an engine one.
extension TrackHistoryFromEngine on engine.TrackHistory {
  /// The session value.
  TrackHistory get toRepo => TrackHistory([
    for (final entry in entries) entry.toRepo,
  ], undoCount: undoCount);
}

/// The session engine result for an engine value.
extension EngineResultFromEngine on engine.EngineResult {
  /// The session value.
  EngineResult get toRepo => EngineResult.values.byName(name);
}

/// The session looper mode for an engine value.
extension LooperModeFromEngine on engine.LooperMode {
  /// The session value.
  LooperMode get toRepo => LooperMode.values.byName(name);
}

/// The session tempo source for an engine value.
extension TempoSourceFromEngine on engine.TempoSource {
  /// The session value.
  TempoSource get toRepo => TempoSource.values.byName(name);
}

/// The engine's history kind for this value.
extension HistoryKindEngine on HistoryKind {
  /// The engine value.
  engine.HistoryKind get toEngine => engine.HistoryKind.values.byName(name);
}

/// The session history kind for an engine value.
extension HistoryKindFromEngine on engine.HistoryKind {
  /// The session value.
  HistoryKind get toRepo => HistoryKind.values.byName(name);
}
