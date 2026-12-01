import 'package:audio_values/audio_values.dart';
import 'package:looper_repository/src/models/looper_values.dart';
import 'package:segno_engine/segno_engine.dart' as engine;

// Maps the looper's values to the engine's and back. Not exported.

/// The result a native `le_result` [code] stands for.
EngineResult engineResultOfCode(int code) =>
    engine.EngineResult.fromCode(code).toRepo;

/// The looper's track phase for an engine phase.
extension TrackStateFromEngine on engine.TrackState {
  /// The looper phase.
  TrackState get toRepo => switch (this) {
    engine.TrackState.empty => TrackState.empty,
    engine.TrackState.recording => TrackState.recording,
    engine.TrackState.overdubbing => TrackState.overdubbing,
    engine.TrackState.playing => TrackState.playing,
    engine.TrackState.stopped => TrackState.stopped,
  };
}

/// The engine's tempo source for this value.
extension TempoSourceEngine on TempoSource {
  /// The engine source.
  engine.TempoSource get toEngine => switch (this) {
    TempoSource.none => engine.TempoSource.none,
    TempoSource.manual => engine.TempoSource.manual,
    TempoSource.tapped => engine.TempoSource.tapped,
    TempoSource.derived => engine.TempoSource.derived,
    TempoSource.external => engine.TempoSource.external,
  };
}

/// The looper's tempo source for an engine source.
extension TempoSourceFromEngine on engine.TempoSource {
  /// The looper source.
  TempoSource get toRepo => switch (this) {
    engine.TempoSource.none => TempoSource.none,
    engine.TempoSource.manual => TempoSource.manual,
    engine.TempoSource.tapped => TempoSource.tapped,
    engine.TempoSource.derived => TempoSource.derived,
    engine.TempoSource.external => TempoSource.external,
  };
}

/// The engine's grid division for this value.
extension GridDivisionEngine on GridDivision {
  /// The engine division.
  engine.GridDivision get toEngine => switch (this) {
    GridDivision.off => engine.GridDivision.off,
    GridDivision.bar => engine.GridDivision.bar,
    GridDivision.half => engine.GridDivision.half,
    GridDivision.quarter => engine.GridDivision.quarter,
    GridDivision.eighth => engine.GridDivision.eighth,
    GridDivision.sixteenth => engine.GridDivision.sixteenth,
  };
}

/// The looper's grid division for an engine division.
extension GridDivisionFromEngine on engine.GridDivision {
  /// The looper division.
  GridDivision get toRepo => switch (this) {
    engine.GridDivision.off => GridDivision.off,
    engine.GridDivision.bar => GridDivision.bar,
    engine.GridDivision.half => GridDivision.half,
    engine.GridDivision.quarter => GridDivision.quarter,
    engine.GridDivision.eighth => GridDivision.eighth,
    engine.GridDivision.sixteenth => GridDivision.sixteenth,
  };
}

/// The engine's record timing for this value.
extension RecordTimingEngine on RecordTiming {
  /// The engine timing.
  engine.RecordTiming get toEngine => switch (this) {
    RecordTiming.immediately => engine.RecordTiming.immediately,
    RecordTiming.loopStart => engine.RecordTiming.loopStart,
    RecordTiming.bar => engine.RecordTiming.bar,
    RecordTiming.half => engine.RecordTiming.half,
    RecordTiming.quarter => engine.RecordTiming.quarter,
    RecordTiming.eighth => engine.RecordTiming.eighth,
    RecordTiming.sixteenth => engine.RecordTiming.sixteenth,
  };
}

/// The engine's recording-start edit for this value.
extension RecordStartEditKindEngine on RecordStartEditKind {
  /// The engine edit kind.
  engine.RecordStartEditKind get toEngine => switch (this) {
    RecordStartEditKind.countIn => engine.RecordStartEditKind.countIn,
    RecordStartEditKind.sound => engine.RecordStartEditKind.sound,
    RecordStartEditKind.restore => engine.RecordStartEditKind.restore,
  };
}

/// The engine's click mode for this value.
extension ClickModeEngine on ClickMode {
  /// The engine mode.
  engine.ClickMode get toEngine => switch (this) {
    ClickMode.off => engine.ClickMode.off,
    ClickMode.rec => engine.ClickMode.rec,
    ClickMode.recFirst => engine.ClickMode.recFirst,
    ClickMode.playRec => engine.ClickMode.playRec,
  };
}

/// The looper's click mode for an engine mode.
extension ClickModeFromEngine on engine.ClickMode {
  /// The looper mode.
  ClickMode get toRepo => switch (this) {
    engine.ClickMode.off => ClickMode.off,
    engine.ClickMode.rec => ClickMode.rec,
    engine.ClickMode.recFirst => ClickMode.recFirst,
    engine.ClickMode.playRec => ClickMode.playRec,
  };
}

/// The engine's looper mode for this value.
extension LooperModeEngine on LooperMode {
  /// The engine mode.
  engine.LooperMode get toEngine => switch (this) {
    LooperMode.multi => engine.LooperMode.multi,
    LooperMode.sync => engine.LooperMode.sync,
    LooperMode.song => engine.LooperMode.song,
    LooperMode.band => engine.LooperMode.band,
    LooperMode.free => engine.LooperMode.free,
  };
}

/// The looper's mode for an engine mode.
extension LooperModeFromEngine on engine.LooperMode {
  /// The looper mode.
  LooperMode get toRepo => switch (this) {
    engine.LooperMode.multi => LooperMode.multi,
    engine.LooperMode.sync => LooperMode.sync,
    engine.LooperMode.song => LooperMode.song,
    engine.LooperMode.band => LooperMode.band,
    engine.LooperMode.free => LooperMode.free,
  };
}

/// The engine's speed for this value.
extension SpeedFactorEngine on SpeedFactor {
  /// The engine factor.
  engine.SpeedFactor get toEngine => switch (this) {
    SpeedFactor.half => engine.SpeedFactor.half,
    SpeedFactor.normal => engine.SpeedFactor.normal,
    SpeedFactor.twice => engine.SpeedFactor.twice,
    SpeedFactor.fourfold => engine.SpeedFactor.fourfold,
    SpeedFactor.eightfold => engine.SpeedFactor.eightfold,
  };
}

/// The looper's speed for an engine factor.
extension SpeedFactorFromEngine on engine.SpeedFactor {
  /// The looper factor.
  SpeedFactor get toRepo => switch (this) {
    engine.SpeedFactor.half => SpeedFactor.half,
    engine.SpeedFactor.normal => SpeedFactor.normal,
    engine.SpeedFactor.twice => SpeedFactor.twice,
    engine.SpeedFactor.fourfold => SpeedFactor.fourfold,
    engine.SpeedFactor.eightfold => SpeedFactor.eightfold,
  };
}

/// The looper's tempo-follow state for an engine state.
extension TempoFollowStateFromEngine on engine.TempoFollowState {
  /// The looper state.
  TempoFollowState get toRepo => switch (this) {
    engine.TempoFollowState.free => TempoFollowState.free,
    engine.TempoFollowState.retimes => TempoFollowState.retimes,
    engine.TempoFollowState.noGrid => TempoFollowState.noGrid,
    engine.TempoFollowState.noFollower => TempoFollowState.noFollower,
    engine.TempoFollowState.busy => TempoFollowState.busy,
  };
}

/// The engine's pitch mode for this value.
extension PitchModeEngine on PitchMode {
  /// The engine mode.
  engine.PitchMode get toEngine => switch (this) {
    PitchMode.unchanged => engine.PitchMode.unchanged,
    PitchMode.followsSpeed => engine.PitchMode.followsSpeed,
  };
}

/// The looper's pitch mode for an engine mode.
extension PitchModeFromEngine on engine.PitchMode {
  /// The looper mode.
  PitchMode get toRepo => switch (this) {
    engine.PitchMode.unchanged => PitchMode.unchanged,
    engine.PitchMode.followsSpeed => PitchMode.followsSpeed,
  };
}

/// The looper's mode gate for an engine gate.
extension LooperModeGateFromEngine on engine.LooperModeGate {
  /// The looper gate.
  LooperModeGate get toRepo => switch (this) {
    engine.LooperModeGate.open => LooperModeGate.open,
    engine.LooperModeGate.capturing => LooperModeGate.capturing,
    engine.LooperModeGate.queued => LooperModeGate.queued,
    engine.LooperModeGate.spans => LooperModeGate.spans,
    engine.LooperModeGate.playing => LooperModeGate.playing,
  };
}

/// The looper's pending launch for an engine action.
extension PendingLaunchActionFromEngine on engine.PendingLaunchAction {
  /// The looper action.
  PendingLaunchAction get toRepo => switch (this) {
    engine.PendingLaunchAction.record => PendingLaunchAction.record,
    engine.PendingLaunchAction.play => PendingLaunchAction.play,
    engine.PendingLaunchAction.overdub => PendingLaunchAction.overdub,
  };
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

/// The engine's length edit for this value.
extension LengthEditEngine on LengthEdit {
  /// The engine edit.
  engine.LengthEdit get toEngine => switch (this) {
    LengthEdit.doubled => engine.LengthEdit.doubled,
    LengthEdit.firstHalf => engine.LengthEdit.firstHalf,
    LengthEdit.lastHalf => engine.LengthEdit.lastHalf,
  };
}

/// The looper's reopen outcome for an engine outcome.
extension ReopenOutcomeFromEngine on engine.ReopenOutcome {
  /// The looper outcome.
  ReopenOutcome get toRepo => switch (this) {
    engine.ReopenOutcome.retained => ReopenOutcome.retained,
    engine.ReopenOutcome.clearedRate => ReopenOutcome.clearedRate,
    engine.ReopenOutcome.clearedCap => ReopenOutcome.clearedCap,
    engine.ReopenOutcome.retainedPartial => ReopenOutcome.retainedPartial,
  };
}

/// The looper's cache state for an engine state.
extension LaneCacheStateFromEngine on engine.LaneCacheState {
  /// The looper state.
  LaneCacheState get toRepo => switch (this) {
    engine.LaneCacheState.live => LaneCacheState.live,
    engine.LaneCacheState.rendering => LaneCacheState.rendering,
    engine.LaneCacheState.cached => LaneCacheState.cached,
    engine.LaneCacheState.failedRetrying => LaneCacheState.failedRetrying,
    engine.LaneCacheState.gaveUp => LaneCacheState.gaveUp,
  };
}

/// The engine's history kind for this value.
extension HistoryKindEngine on HistoryKind {
  /// The engine kind.
  engine.HistoryKind get toEngine => switch (this) {
    HistoryKind.layer => engine.HistoryKind.layer,
    HistoryKind.clear => engine.HistoryKind.clear,
    HistoryKind.peel => engine.HistoryKind.peel,
    HistoryKind.length => engine.HistoryKind.length,
    HistoryKind.bounce => engine.HistoryKind.bounce,
  };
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
