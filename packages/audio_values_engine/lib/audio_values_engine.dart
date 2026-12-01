/// The engine mapping of the `audio_values` types that more than one audio
/// repository sends to or reads from the engine. Values with the same names
/// on both sides map by name. A repository keeps its own mappers for the
/// types only it maps.
library;

import 'package:audio_values/audio_values.dart';
import 'package:segno_engine/segno_engine.dart' as engine;

/// The result for an engine result.
extension EngineResultFromEngine on engine.EngineResult {
  /// The shared value.
  EngineResult get toRepo => EngineResult.values.byName(name);
}

/// The audition start for an engine one.
extension AuditionStartFromEngine on engine.AuditionStart {
  /// The shared value.
  AuditionStart get toRepo => AuditionStart(
    result: result.toRepo,
    frames: frames,
    rate: rate,
    sourceRate: sourceRate,
    truncated: truncated,
    cancelled: cancelled,
  );
}

/// The track phase for an engine phase.
extension TrackStateFromEngine on engine.TrackState {
  /// The shared value.
  TrackState get toRepo => TrackState.values.byName(name);
}

/// The engine's looper mode for this value.
extension LooperModeEngine on LooperMode {
  /// The engine value.
  engine.LooperMode get toEngine => engine.LooperMode.values.byName(name);
}

/// The looper mode for an engine mode.
extension LooperModeFromEngine on engine.LooperMode {
  /// The shared value.
  LooperMode get toRepo => LooperMode.values.byName(name);
}

/// The engine's tempo source for this value.
extension TempoSourceEngine on TempoSource {
  /// The engine value.
  engine.TempoSource get toEngine => engine.TempoSource.values.byName(name);
}

/// The tempo source for an engine source.
extension TempoSourceFromEngine on engine.TempoSource {
  /// The shared value.
  TempoSource get toRepo => TempoSource.values.byName(name);
}

/// The engine's history kind for this value.
extension HistoryKindEngine on HistoryKind {
  /// The engine value.
  engine.HistoryKind get toEngine => engine.HistoryKind.values.byName(name);
}

/// The history kind for an engine kind.
extension HistoryKindFromEngine on engine.HistoryKind {
  /// The shared value.
  HistoryKind get toRepo => HistoryKind.values.byName(name);
}

/// The engine's history entry for this value.
extension HistoryEntryEngine on HistoryEntry {
  /// The engine value.
  engine.HistoryEntry get toEngine =>
      engine.HistoryEntry(kind.toEngine, skipped: skipped, start: start);
}

/// The history entry for an engine entry.
extension HistoryEntryFromEngine on engine.HistoryEntry {
  /// The shared value.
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

/// The track history for an engine history.
extension TrackHistoryFromEngine on engine.TrackHistory {
  /// The shared value.
  TrackHistory get toRepo => TrackHistory([
    for (final entry in entries) entry.toRepo,
  ], undoCount: undoCount);
}
