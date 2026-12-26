part of 'performance_recorder_cubit.dart';

/// Why a capture stopped before disarm (D-FAIL): reported inside
/// [PerformanceRecordStoppedEarly].
enum PerformanceStopReason {
  /// A write to the export volume failed mid-capture — a full disk, a quota,
  /// a read-only remount or an I/O error.
  ///
  /// Named for the common case, but the message must not assert it: three of
  /// the four causes leave the volume with space on it, and telling the
  /// operator to free some sends them after the wrong thing.
  diskFull,

  /// The export volume reached its reserve: every stream ends at the last
  /// whole frame it could hold above it (#1198).
  reserveReached,

  /// The storage fell behind and a capture ring overflowed: the take ends at
  /// the first frame that could not be kept, with no gap filled (#1198).
  slowStorage,

  /// The audio device changed mid-capture, forcing a reconfigure that can't
  /// keep the capture taps running.
  deviceChanged,

  /// The USB drive the take was recording to went away (pulled, or failed)
  /// while it recorded (#1177). The loops keep playing.
  volumeLost,

  /// Nothing happened for [PerformanceRepository.idleStopAfter]: no
  /// press, no transport change, no edit, no input above the playing level
  /// (#1767). Everything recorded is kept.
  idle,

  /// The take reached its longest length
  /// ([PerformanceRepository.longestTake], #1767). Everything recorded
  /// is kept.
  lengthLimit,
}

/// Why a stopped take ended on idle instead of Completed (#1639).
enum PerformanceTakeFailure {
  /// Its finalize failed: the take is kept unfinalized on disk (on
  /// Internal, the next start tries to recover it).
  notSaved,

  /// Its USB drive went away before it was finalized. It is finished when the
  /// drive comes back.
  driveLost,

  /// It was finalized, but delivering it (its render result, its DAW
  /// project) failed. Its files are kept.
  notFinished,
}

/// The outcome of a finished capture, carried by
/// [PerformanceRecorderCompleted].
sealed class PerformanceRecordResult extends Equatable {
  const new();
}

/// The bundle finalized and every stem rendered successfully.
class PerformanceRecordDone extends PerformanceRecordResult {
  /// Creates a [PerformanceRecordDone] pointing at the finished bundle.
  const new(this.path);

  /// The capture bundle's directory.
  final String path;

  @override
  List<Object?> get props => [path];
}

/// The bundle finalized, but at least one stem failed to render — the
/// captures themselves (master/inputs/loops) are still delivered intact
/// (partial success, matching `PerformanceRepository.renderTrackStatuses`).
class PerformanceRecordPartial extends PerformanceRecordResult {
  /// Creates a [PerformanceRecordPartial] pointing at the still-usable bundle.
  const new(this.path);

  /// The capture bundle's directory.
  final String path;

  @override
  List<Object?> get props => [path];
}

/// The capture stopped before a normal disarm — [reason] explains why.
/// Whatever was captured up to that point is still finalized and delivered
/// at [path], same as [PerformanceRecordDone]/[PerformanceRecordPartial].
class PerformanceRecordStoppedEarly extends PerformanceRecordResult {
  /// Creates a [PerformanceRecordStoppedEarly] pointing at the delivered
  /// bundle, for [reason].
  const new(this.path, this.reason);

  /// The capture bundle's directory.
  final String path;

  /// Why the capture stopped.
  final PerformanceStopReason reason;

  @override
  List<Object?> get props => [path, reason];
}

/// The full lifecycle of a performance-recording capture, observed from
/// [PerformanceRepository] plus the render/`.als` pipeline this cubit itself
/// drives. Sealed so every transition is exhaustively handled at the call
/// site (UI `switch` expressions, `BlocListener.listenWhen`) rather than by
/// convention.
sealed class PerformanceRecorderState extends Equatable {
  const new();
}

/// Not armed. Boot-time crash salvage asks no questions here — it runs
/// silently inside [PerformanceRepository.runBootRecovery] (D-SALVAGE,
/// #679); [recovering] is the one honest fact idle carries about it.
class PerformanceRecorderIdle extends PerformanceRecorderState {
  /// Creates a [PerformanceRecorderIdle].
  const new({
    this.lowDiskBlocked = false,
    this.recovering = false,
    this.refusedBy,
    this.busyWith,
    this.driveUnavailable = false,
    this.refusal = 0,
    this.notRecovered = 0,
    this.takeFailed,
  });

  /// An arm was refused because the export volume is already below the
  /// free-space floor (#640).
  ///
  /// Set on the idle state the refused arm lands back on, so the UI can say
  /// why nothing happened — a refusal the operator cannot see is
  /// indistinguishable from a dead control.
  final bool lowDiskBlocked;

  /// The boot-time background salvage is still finalizing/rendering a
  /// crashed capture. Not a prompt (there is no question to answer, and no
  /// dialog keys off this) — it exists so the record button can disable and
  /// say why, instead of looking alive while
  /// [PerformanceRepository.arm]'s in-flight gates silently refuse every
  /// press: a refusal the operator cannot see is indistinguishable from a
  /// dead control.
  final bool recovering;

  /// The operation in flight that refused the last arm at its commit (a
  /// session being opened, an audio change, a calibration, a shutdown), or
  /// null. The guard table is checked when the take would start, not when
  /// the control was pressed (accepted behaviour 6.12).
  final GuardKind? refusedBy;

  /// The work still in flight that refused the last arm (a take finalizing
  /// or recovering, a render), or null. Capture is available again when it
  /// ends (#1633).
  final PerformanceArmBusy? busyWith;

  /// The last arm was refused because the chosen USB drive could not take a
  /// recording any more (gone, read-only, being ejected) between the choice
  /// and the press.
  final bool driveUnavailable;

  /// Which refusal this is: the cubit counts every refused arm, for
  /// [lowDiskBlocked], [refusedBy] and [busyWith] alike. Without it a second
  /// refused press would emit a state equal to the first, the cubit would
  /// drop it, and the operator would see no answer to the second press.
  final int refusal;

  /// Takes the boot salvage could not recover this boot (a raw take too
  /// large to convert yet, a damaged sidecar, a salvage the app did not
  /// survive, #1747). Each stays where it is with every file kept; the
  /// player is told once, as the salvage settles, and can try again.
  final int notRecovered;

  /// The take that just stopped could not be saved or finished, or null.
  /// The recorder lands here instead of staying on its saving or rendering
  /// face, so Capture is available again and the player is told (#1639).
  final PerformanceTakeFailure? takeFailed;

  @override
  List<Object?> get props => [
    lowDiskBlocked,
    recovering,
    refusedBy,
    busyWith,
    driveUnavailable,
    refusal,
    notRecovered,
    takeFailed,
  ];
}

/// Armed: the engine's capture taps are running. [elapsed] and [overrun]
/// mirror the engine snapshot's own perf fields (part 1) so the
/// armed-indicator widget can show a live readout without a second data
/// path.
class PerformanceRecorderArmed extends PerformanceRecorderState {
  /// Creates a [PerformanceRecorderArmed].
  const new({
    required this.elapsed,
    required this.overrun,
    this.lowDiskWarning = false,
    this.volumeLabel,
  });

  /// Time elapsed since arm.
  final Duration elapsed;

  /// Whether the capture has dropped at least one frame (a ring overrun) —
  /// surfaced as a glitch flag, not a failure; the capture keeps running.
  final bool overrun;

  /// A one-time, non-blocking low-free-space check sampled at arm time
  /// (D-FAIL) — carried through every tick of this armed session rather than
  /// re-checked continuously.
  final bool lowDiskWarning;

  /// The label of the USB drive this take records to (pen 48 `FwjUV`
  /// "SEGNO USB"), or null on Internal.
  final String? volumeLabel;

  @override
  List<Object?> get props => [elapsed, overrun, lowDiskWarning, volumeLabel];
}

/// Disarmed; converting raw PCM to WAV and assembling the bundle
/// (`PerformanceRepository.disarm`'s own `finalizing` phase). Brief —
/// there is nothing for the UI to show progress for.
class PerformanceRecorderFinalizing extends PerformanceRecorderState {
  /// Creates a [PerformanceRecorderFinalizing].
  const new({
    this.refusal = 0,
    this.refusedWith,
    this.elapsed = Duration.zero,
    this.endedBySessionChange = false,
  });

  /// Arms refused so far (see [PerformanceRecorderIdle.refusal]): a Capture
  /// press while the take is saved bumps it, and the UI says why (#1633).
  final int refusal;

  /// Why the last press in this state was refused, or null before any was.
  final PerformanceArmRefusal? refusedWith;

  /// How long the take ran: the band's `SAVING` keeps showing it.
  final Duration elapsed;

  /// An Open or a New session ended the take: nothing about it is drawn
  /// over the new session (see
  /// [PerformanceRecorderRendering.endedBySessionChange]).
  final bool endedBySessionChange;

  @override
  List<Object?> get props => [
    refusal,
    refusedWith,
    elapsed,
    endedBySessionChange,
  ];
}

/// The bundle is finalized; the offline dry/wet/master render (parts 7-8)
/// and the `.als`/`fx-chains.txt` generation (parts 9-10) this cubit itself
/// drives are in progress. [percent] mirrors
/// `PerformanceRepository.renderProgress.progressPercent`. Arm is refused
/// while in this state (umbrella — no render queue).
class PerformanceRecorderRendering extends PerformanceRecorderState {
  /// Creates a [PerformanceRecorderRendering].
  const new({
    required this.percent,
    this.name,
    this.refusal = 0,
    this.refusedWith,
    this.stoppedOnItsOwn = false,
    this.endedBySessionChange = false,
  });

  /// Render completion, `0..100`.
  final int percent;

  /// The capture's folder name, so the rendering dialog can say WHICH capture
  /// is being written (`SESSION & CAPTURE / capture-rendering` opens with it).
  /// Null when the cubit does not know it — the dialog drops the prefix.
  final String? name;

  /// Arms refused so far (see [PerformanceRecorderIdle.refusal]): a Capture
  /// press while the take renders bumps it, and the UI says why (#1633).
  final int refusal;

  /// Why the last press in this state was refused, or null before any was.
  /// Not always the render: this cubit writes the DAW project after the
  /// engine's render ends, when the guard table may be what refused it.
  final PerformanceArmRefusal? refusedWith;

  /// The take stopped on its own, with nobody playing or at its longest
  /// length (#1767): nobody is there to watch it render, so the capture
  /// dialog does not open for it; the player is told when they come back.
  final bool stoppedOnItsOwn;

  /// An Open or a New session ended the take: the capture dialog does not open
  /// over the new session, and the stage says the recording was saved once
  /// it is delivered (#1229, #1910).
  final bool endedBySessionChange;

  @override
  List<Object?> get props => [
    percent,
    name,
    refusal,
    refusedWith,
    stoppedOnItsOwn,
    endedBySessionChange,
  ];
}

/// The capture is fully finished: bundle finalized, render (and `.als`
/// generation) settled. [discarded] is the short-capture auto-discard
/// signal (< 2s captured with zero logged events) — a `BlocListener` reacts
/// to it to show a notice, matching the plan's "no ephemeral state" rule:
/// this is a ordinary field on an ordinary transition, not a one-shot state
/// of its own.
class PerformanceRecorderCompleted extends PerformanceRecorderState {
  /// Creates a [PerformanceRecorderCompleted] with a delivered [result].
  const new(
    this.result, {
    this.tracks = const [],
    this.duration,
    this.hadGlitch = false,
    this.endedBySessionChange = false,
  }) : discarded = false;

  /// Creates a [PerformanceRecorderCompleted] for a capture too short to
  /// deliver (< 2 s, nothing logged) — auto-discarded rather than finalized.
  const new discardedShort()
    : result = null,
      discarded = true,
      tracks = const [],
      duration = null,
      hadGlitch = false,
      endedBySessionChange = false;

  /// The capture's outcome, or `null` when [discarded].
  final PerformanceRecordResult? result;

  /// Whether this capture was auto-discarded (too short, nothing logged)
  /// rather than delivered.
  final bool discarded;

  /// Every exported channel's `daw_export` [DawTrack]; the completion
  /// dialog's subtitle counts them. Populated by the same
  /// `DawManifestReader.read` call the cubit already makes to build
  /// `.als`/`fx-chains.txt`; empty when [discarded] or when the manifest
  /// couldn't be read.
  final List<DawTrack> tracks;

  /// How long the capture ran, wall clock, or null when unknown (a recovered
  /// boot capture has no armed-at to measure from). The completion dialog's
  /// subtitle prints it beside the track count, as the pen draws it.
  final Duration? duration;

  /// Whether the engine reported dropped capture frames (ring overruns) at
  /// any point while armed. Latched by the cubit's armed tick: the overrun
  /// counter lives on the live snapshot, which is gone by the time the
  /// capture completes — so the fact has to be carried, not re-read.
  final bool hadGlitch;

  /// An Open or a New session ended the take (see
  /// [PerformanceRecorderRendering.endedBySessionChange]).
  final bool endedBySessionChange;

  @override
  List<Object?> get props => [
    result,
    discarded,
    tracks,
    duration,
    hadGlitch,
    endedBySessionChange,
  ];
}
