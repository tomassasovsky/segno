import 'package:audio_values/audio_values.dart';
import 'package:looper_repository/src/models/looper_values.dart';
import 'package:looper_repository/src/models/selected_render.dart';
import 'package:segno_engine/segno_engine.dart' as engine;

// Maps the looper's values to the engine's and back. Not exported.

/// The result a native `le_result` [code] stands for.
EngineResult engineResultOfCode(int code) =>
    engine.EngineResult.fromCode(code).toRepo;

/// The looper's track phase for an engine phase.
extension TrackStateFromEngine on engine.TrackState {
  /// The looper phase.
  TrackState get toRepo => TrackState.values.byName(name);
}

/// The engine's tempo source for this value.
extension TempoSourceEngine on TempoSource {
  /// The engine source.
  engine.TempoSource get toEngine => engine.TempoSource.values.byName(name);
}

/// The looper's tempo source for an engine source.
extension TempoSourceFromEngine on engine.TempoSource {
  /// The looper source.
  TempoSource get toRepo => TempoSource.values.byName(name);
}

/// The engine's grid division for this value.
extension GridDivisionEngine on GridDivision {
  /// The engine division.
  engine.GridDivision get toEngine => engine.GridDivision.values.byName(name);
}

/// The looper's grid division for an engine division.
extension GridDivisionFromEngine on engine.GridDivision {
  /// The looper division.
  GridDivision get toRepo => GridDivision.values.byName(name);
}

/// The engine's record timing for this value.
extension RecordTimingEngine on RecordTiming {
  /// The engine timing.
  engine.RecordTiming get toEngine => engine.RecordTiming.values.byName(name);
}

/// The engine's recording-start edit for this value.
extension RecordStartEditKindEngine on RecordStartEditKind {
  /// The engine edit kind.
  engine.RecordStartEditKind get toEngine =>
      engine.RecordStartEditKind.values.byName(name);
}

/// The engine's click mode for this value.
extension ClickModeEngine on ClickMode {
  /// The engine mode.
  engine.ClickMode get toEngine => engine.ClickMode.values.byName(name);
}

/// The looper's click mode for an engine mode.
extension ClickModeFromEngine on engine.ClickMode {
  /// The looper mode.
  ClickMode get toRepo => ClickMode.values.byName(name);
}

/// The engine's looper mode for this value.
extension LooperModeEngine on LooperMode {
  /// The engine mode.
  engine.LooperMode get toEngine => engine.LooperMode.values.byName(name);
}

/// The looper's mode for an engine mode.
extension LooperModeFromEngine on engine.LooperMode {
  /// The looper mode.
  LooperMode get toRepo => LooperMode.values.byName(name);
}

/// The engine's speed for this value.
extension SpeedFactorEngine on SpeedFactor {
  /// The engine factor.
  engine.SpeedFactor get toEngine => engine.SpeedFactor.values.byName(name);
}

/// The looper's speed for an engine factor.
extension SpeedFactorFromEngine on engine.SpeedFactor {
  /// The looper factor.
  SpeedFactor get toRepo => SpeedFactor.values.byName(name);
}

/// The looper's tempo-follow state for an engine state.
extension TempoFollowStateFromEngine on engine.TempoFollowState {
  /// The looper state.
  TempoFollowState get toRepo => TempoFollowState.values.byName(name);
}

/// The engine's pitch mode for this value.
extension PitchModeEngine on PitchMode {
  /// The engine mode.
  engine.PitchMode get toEngine => engine.PitchMode.values.byName(name);
}

/// The looper's pitch mode for an engine mode.
extension PitchModeFromEngine on engine.PitchMode {
  /// The looper mode.
  PitchMode get toRepo => PitchMode.values.byName(name);
}

/// The looper's mode gate for an engine gate.
extension LooperModeGateFromEngine on engine.LooperModeGate {
  /// The looper gate.
  LooperModeGate get toRepo => LooperModeGate.values.byName(name);
}

/// The looper's pending launch for an engine action.
extension PendingLaunchActionFromEngine on engine.PendingLaunchAction {
  /// The looper action.
  PendingLaunchAction get toRepo => PendingLaunchAction.values.byName(name);
}

/// The engine's fade image for this value.
extension FadeImageEngine on FadeImage {
  /// The engine image.
  engine.FadeImage get toEngine => engine.FadeImage(
    amount: amount,
    target: target,
    fullTravelSeconds: fullTravelSeconds,
    lifetime: lifetime,
    generation: generation,
  );
}

/// The looper's fade image for an engine image.
extension FadeImageFromEngine on engine.FadeImage {
  /// The looper image.
  FadeImage get toRepo => FadeImage(
    amount: amount,
    target: target,
    fullTravelSeconds: fullTravelSeconds,
    lifetime: lifetime,
    generation: generation,
  );
}

/// The looper's command result for an engine result.
extension EngineResultFromEngine on engine.EngineResult {
  /// The looper result.
  EngineResult get toRepo => EngineResult.values.byName(name);
}

/// The engine's length edit for this value.
extension LengthEditEngine on LengthEdit {
  /// The engine edit.
  engine.LengthEdit get toEngine => engine.LengthEdit.values.byName(name);
}

/// The looper's reopen outcome for an engine outcome.
extension ReopenOutcomeFromEngine on engine.ReopenOutcome {
  /// The looper outcome.
  ReopenOutcome get toRepo => ReopenOutcome.values.byName(name);
}

/// The looper's cache state for an engine state.
extension LaneCacheStateFromEngine on engine.LaneCacheState {
  /// The looper state.
  LaneCacheState get toRepo => LaneCacheState.values.byName(name);
}

/// The engine's history kind for this value.
extension HistoryKindEngine on HistoryKind {
  /// The engine kind.
  engine.HistoryKind get toEngine => engine.HistoryKind.values.byName(name);
}

/// The engine's history entry for this value.
extension HistoryEntryEngine on HistoryEntry {
  /// The engine entry.
  engine.HistoryEntry get toEngine =>
      engine.HistoryEntry(kind.toEngine, skipped: skipped, start: start);
}

/// The engine's track history for this value.
extension TrackHistoryEngine on TrackHistory {
  /// The engine history.
  engine.TrackHistory get toEngine => engine.TrackHistory([
    for (final entry in entries) entry.toEngine,
  ], undoCount: undoCount);
}

/// The looper's readout of an engine render plan.
extension SelectedRenderPlanFromEngine on engine.RenderPlan {
  /// The readout of this plan at [sampleRate] with [beatsPerBar] beats to the
  /// bar. Without a time signature ([beatsPerBar] below 1) a bar is four
  /// beats, the engine's own default for a chosen length, so the readout and
  /// the rendered length agree.
  SelectedRenderPlan toRepo({
    required int sampleRate,
    required int beatsPerBar,
  }) {
    final beats = tempoSet ? beatsMilli / 1000 : null;
    final perBar = beatsPerBar > 0 ? beatsPerBar : 4;
    return SelectedRenderPlan(
      frames: frames,
      seconds: sampleRate > 0 ? frames / sampleRate : 0,
      commonCycle: method == engine.RenderMethod.commonCycle,
      beats: beats,
      bars: beats != null ? beats / perBar : null,
      pluginTracks: pluginTracks,
      fadedTracks: fadedTracks,
      pendingTracks: pendingTracks,
      onceCutTracks: onceCutTracks,
    );
  }
}
