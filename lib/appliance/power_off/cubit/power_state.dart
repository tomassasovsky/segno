part of 'power_cubit.dart';

/// What the person chose on Power options.
enum PowerAction {
  /// Save, then reboot (into a staged update when one is staged).
  restart,

  /// Save, then halt.
  shutDown,
}

/// Where the power flow is.
enum PowerPhase {
  /// No power UI.
  idle,

  /// A take, an update or a transfer in flight ([PowerState.refusal]) —
  /// Keep playing only.
  refuse,

  /// Power options: Cancel / Restart / Shut down.
  options,

  /// Shut down without saving was chosen and asks once more: Go back / Shut
  /// down without saving.
  confirmDiscard,

  /// A performance is being recorded, and Segno asks whether to finish and
  /// save it first ([PowerState.action] says before what): Keep recording /
  /// Save and shut down.
  confirmRecording,

  /// The recording is finished and whole on its drive, but had stopped by
  /// itself before the answer, so it is shorter than the player may think
  /// ([PowerState.recordingLength]): Shut down (or Restart) only.
  recordingStopped,

  /// Transport stopping, settings flushing, session writing, storage
  /// settling. Non-cancellable.
  saving,

  /// The save did not complete. Segno stays on; Stay on or Retry.
  saveFailed,

  /// Safe to switch off, or Restarting. Non-cancellable.
  goodbye,

  /// The save landed, but the restart or the switch-off itself failed. Segno
  /// stays on; Stay on or Retry.
  resetFailed,
}

/// State of [PowerCubit].
class PowerState extends Equatable {
  /// Creates a [PowerState].
  const new({
    this.phase = PowerPhase.idle,
    this.action,
    this.refusal,
    this.step,
    this.session,
    this.savedAt,
    this.slow = false,
    this.recording = false,
    this.stemsPercent,
    this.failure = PowerFailure.session,
    this.recordingLength,
  }) : assert(
         (phase == PowerPhase.refuse) == (refusal != null),
         'a refusal names its reason, and only a refusal has one',
       ),
       assert(
         (phase == PowerPhase.saving) == (step != null),
         'the save names its current step, and only the save has one',
       ),
       assert(
         (phase == PowerPhase.recordingStopped) == (recordingLength != null),
         'a recording that stopped by itself says how long it is',
       ),
       assert(!slow || phase == PowerPhase.saving, 'only a save is slow');

  /// Current phase.
  final PowerPhase phase;

  /// The committed action, null before a choice.
  final PowerAction? action;

  /// What refused, in [PowerPhase.refuse]; null in every other phase. Kept
  /// from the press, so the refusal does not change its words when what
  /// refused ends while it is up.
  final PowerRefusal? refusal;

  /// The stage the save is in, in [PowerPhase.saving]; null in every other
  /// phase.
  final PowerStep? step;

  /// The name the commit saves the session under, from the commit onwards,
  /// and the name it was written under once the write has landed;
  /// null when nothing is written (an empty unnamed session, or a shutdown
  /// without saving) and before a commit.
  final String? session;

  /// When the session write landed, from then on; null until it has, and
  /// when nothing was written.
  final DateTime? savedAt;

  /// The save has run longer than `PowerCubit.slowSave`, so its face shows.
  /// A faster save shows no face before the goodbye.
  final bool slow;

  /// The commit finishes a performance being recorded first, so its save has
  /// steps for it.
  final bool recording;

  /// How far the recording's stems are, in [PowerStep.renderStems]; null
  /// until it is known.
  final int? stemsPercent;

  /// What failed, in [PowerPhase.saveFailed].
  final PowerFailure failure;

  /// How long the recording that stopped by itself is, in
  /// [PowerPhase.recordingStopped]; null in every other phase.
  final Duration? recordingLength;

  /// Any power UI is up — extra `KEY_POWER` is ignored.
  bool get isUiUp => phase != PowerPhase.idle;

  /// The last save runs or is done, and Segno is about to end.
  bool get isShuttingDown =>
      phase == PowerPhase.saving ||
      phase == PowerPhase.goodbye ||
      phase == PowerPhase.resetFailed;

  /// Scrim / pedal / Cancel / Stay on may abort.
  bool get isDismissible =>
      phase == PowerPhase.refuse ||
      phase == PowerPhase.options ||
      phase == PowerPhase.confirmDiscard ||
      phase == PowerPhase.confirmRecording ||
      phase == PowerPhase.recordingStopped ||
      phase == PowerPhase.saveFailed ||
      phase == PowerPhase.resetFailed;

  /// The power panel shows this phase; the host opens the panel on it. In
  /// any other phase the panel keeps what it showed last, while idle, the
  /// save and the goodbye close it.
  bool get shownInPanel =>
      phase == PowerPhase.refuse ||
      phase == PowerPhase.options ||
      phase == PowerPhase.confirmDiscard ||
      phase == PowerPhase.confirmRecording ||
      phase == PowerPhase.recordingStopped ||
      phase == PowerPhase.saveFailed ||
      phase == PowerPhase.resetFailed;

  /// The stages this save runs, in order: the session write only when there
  /// is a session to write, the recording's only when one was finished.
  List<PowerStep> get steps => [
    if (recording) PowerStep.finishRecording,
    PowerStep.stopPlayback,
    PowerStep.saveSettings,
    if (session != null) PowerStep.writeSession,
    if (recording) PowerStep.renderStems,
    PowerStep.finishOnDisk,
  ];

  /// The share of [steps] finished, `0..1`; 0 outside [PowerPhase.saving].
  double get progress {
    final current = step;
    if (current == null) return 0;
    final all = steps;
    return (all.indexOf(current) + (stemsPercent ?? 0) / 100) / all.length;
  }

  @override
  List<Object?> get props => [
    phase,
    action,
    refusal,
    step,
    session,
    savedAt,
    slow,
    recording,
    stemsPercent,
    failure,
    recordingLength,
  ];
}
