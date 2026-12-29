import 'package:audio_values/audio_values.dart';
import 'package:audio_values_engine/audio_values_engine.dart';
import 'package:looper_repository/src/models/clock_sync.dart';
import 'package:looper_repository/src/models/looper_values.dart';
import 'package:looper_repository/src/models/selected_render.dart';
import 'package:segno_engine/segno_engine.dart' as engine;

// The mappers more than one audio repository shares.
export 'package:audio_values_engine/audio_values_engine.dart';

// Maps the looper's values to the engine's and back. Not exported.

/// The result a native `le_result` [code] stands for.
EngineResult engineResultOfCode(int code) =>
    engine.EngineResult.fromCode(code).toRepo;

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

/// The engine's speed for this value.
extension SpeedFactorEngine on SpeedFactor {
  /// The engine factor.
  engine.SpeedFactor get toEngine => engine.SpeedFactor.values.byName(name);
}

/// The looper's tempo-follow state for an engine state.
extension TempoFollowStateFromEngine on engine.TempoFollowState {
  /// The looper state.
  TempoFollowState get toRepo => TempoFollowState.values.byName(name);
}

/// The engine's monitor-through setting for this value.
extension MonitorThroughEngine on MonitorThrough {
  /// The engine setting.
  engine.MonitorThrough get toEngine =>
      engine.MonitorThrough.values.byName(name);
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

/// The engine's Quantize setting for this value.
extension LoopQuantizeEngine on LoopQuantize {
  /// The engine setting.
  engine.LoopQuantize get toEngine => engine.LoopQuantize(
    engine.LoopQuantizeNote.values.byName(note.name),
    amount: amount,
  );
}

/// The looper's Quantize setting for an engine one.
extension LoopQuantizeFromEngine on engine.LoopQuantize {
  /// The looper setting.
  LoopQuantize get toRepo =>
      LoopQuantize(LoopQuantizeNote.values.byName(note.name), amount: amount);
}

/// The looper's Quantize state for an engine state.
extension LoopQuantizeStateFromEngine on engine.LoopQuantizeState {
  /// The looper state.
  LoopQuantizeState get toRepo => LoopQuantizeState.values.byName(name);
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

/// The engine's way to stop a track for this value.
extension TrackStopEngine on TrackStop {
  /// The engine value.
  engine.TrackStop get toEngine => engine.TrackStop.values.byName(name);
}

/// The looper's waiting start or stop for an engine one.
extension TrackWaitFromEngine on engine.TrackWait {
  /// The looper value.
  TrackWait get toRepo => TrackWait.values.byName(name);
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

/// The engine's looper mode for this value.
extension LooperModeEngine on LooperMode {
  /// The engine value.
  engine.LooperMode get toEngine => engine.LooperMode.values.byName(name);
}

/// The engine's tempo source for this value.
extension TempoSourceEngine on TempoSource {
  /// The engine value.
  engine.TempoSource get toEngine => engine.TempoSource.values.byName(name);
}

/// The engine's clock vector for these settings.
extension ClockSettingsEngine on ClockSettings {
  /// The engine vector.
  engine.ClockSyncVector get toEngine => engine.ClockSyncVector(
    sourcePort: sourcePort,
    followTransport: followTransport,
    lossPolicy: engine.ClockLossPolicy.values.byName(lossPolicy.name),
  );
}

/// What the engine sends an output for this value.
extension ClockOutputEngine on ClockOutput {
  /// The engine value.
  engine.ClockOutputConfig get toEngine => engine.ClockOutputConfig(
    clock: clock,
    playStop: playStop,
    offsetMs: offsetMs,
    thru: thru,
  );
}

/// The looper's clock state for an engine state.
extension ClockStateFromEngine on engine.ClockState {
  /// The looper state.
  ClockState get toRepo => ClockState.values.byName(name);
}

/// The looper's reading of the engine's clock follower.
extension ClockStatusFromEngine on engine.ClockSyncSnapshot {
  /// The looper value.
  ClockStatus get toRepo => ClockStatus(
    state: state.toRepo,
    bpm: bpm,
    outOfRange: outOfRange,
    tempoHeld: tempoHeld,
    losses: losses,
    detaches: detaches,
    songPositionsRefused: songPositionsRefused,
  );
}
