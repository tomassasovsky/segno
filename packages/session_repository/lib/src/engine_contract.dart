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

/// The session looper mode for an engine value.
extension LooperModeFromEngine on engine.LooperMode {
  /// The session value.
  LooperMode get toRepo => switch (this) {
    engine.LooperMode.multi => LooperMode.multi,
    engine.LooperMode.sync => LooperMode.sync,
    engine.LooperMode.song => LooperMode.song,
    engine.LooperMode.band => LooperMode.band,
    engine.LooperMode.free => LooperMode.free,
  };
}

/// The session tempo source for an engine value.
extension TempoSourceFromEngine on engine.TempoSource {
  /// The session value.
  TempoSource get toRepo => switch (this) {
    engine.TempoSource.none => TempoSource.none,
    engine.TempoSource.manual => TempoSource.manual,
    engine.TempoSource.tapped => TempoSource.tapped,
    engine.TempoSource.derived => TempoSource.derived,
    engine.TempoSource.external => TempoSource.external,
  };
}

/// The engine's history kind for this value.
extension HistoryKindEngine on HistoryKind {
  /// The engine value.
  engine.HistoryKind get toEngine => switch (this) {
    HistoryKind.layer => engine.HistoryKind.layer,
    HistoryKind.clear => engine.HistoryKind.clear,
    HistoryKind.peel => engine.HistoryKind.peel,
    HistoryKind.length => engine.HistoryKind.length,
    HistoryKind.bounce => engine.HistoryKind.bounce,
  };
}

/// The session history kind for an engine value.
extension HistoryKindFromEngine on engine.HistoryKind {
  /// The session value.
  HistoryKind get toRepo => switch (this) {
    engine.HistoryKind.layer => HistoryKind.layer,
    engine.HistoryKind.clear => HistoryKind.clear,
    engine.HistoryKind.peel => HistoryKind.peel,
    engine.HistoryKind.length => HistoryKind.length,
    engine.HistoryKind.bounce => HistoryKind.bounce,
  };
}
