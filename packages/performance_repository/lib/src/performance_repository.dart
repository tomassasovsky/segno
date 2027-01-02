import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:audio_values/audio_values.dart';
import 'package:daw_export/daw_export.dart'
    show
        DawManifestReader,
        DawTrack,
        EventLogReader,
        FxChainsWriter,
        TakePedalsReader,
        TakeSourcePedals,
        buildAls,
        liveProjectInfoFolder;
import 'package:meta/meta.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/src/drive_take.dart';
import 'package:performance_repository/src/engine_contract.dart';
import 'package:performance_repository/src/legacy_capture.dart';
import 'package:performance_repository/src/listening_copies.dart';
import 'package:performance_repository/src/models/arm_refusal.dart';
import 'package:performance_repository/src/models/capture_readings.dart';
import 'package:performance_repository/src/models/capture_summary.dart';
import 'package:performance_repository/src/models/perf_stop_reason.dart';
import 'package:performance_repository/src/models/performance_chains.dart';
import 'package:performance_repository/src/models/performance_manifest.dart';
import 'package:performance_repository/src/models/performance_names.dart';
import 'package:performance_repository/src/models/recording_format.dart';
import 'package:performance_repository/src/models/remade_sound.dart';
import 'package:performance_repository/src/models/saved_audio.dart';
import 'package:performance_repository/src/models/track_remake.dart';
import 'package:performance_repository/src/models/unfinalized_capture.dart';
import 'package:performance_repository/src/performance_capture_status.dart';
import 'package:performance_repository/src/performance_exception.dart';
import 'package:performance_repository/src/performance_slug.dart';
import 'package:performance_repository/src/remade_sounds.dart';
import 'package:performance_repository/src/take_recovery.dart';
import 'package:segno_engine/segno_engine.dart'
    hide AuditionStart, EngineResult, PerfStopReason, TrackState;
import 'package:segno_engine/segno_engine.dart' as engine show TrackState;
import 'package:wav_codec/wav_codec.dart';

/// Owns the performance-recording capture lifecycle end-to-end.
///
/// Composes [AudioEngine] (never `NativeAudioEngine`) the same way every other
/// repository does. A capture's directory IS its final bundle location from
/// the moment of [arm] — `{exportsRoot}/<slug>/` — so there is no separate
/// temp-then-move step: the continuous taps (master/monitor, `perf_drain.c`,
/// written as float WAV parts) and this layer's own settled-lane WAV exports
/// all land directly where the finished bundle expects them, and [disarm]
/// only needs to merge the snapshot metadata into the sidecar.
class PerformanceRepository {
  /// Creates a [PerformanceRepository] driving [_engine].
  ///
  /// [_exportsRoot] resolves the `exports/` root directory new bundles are
  /// created under (mirrors `SessionRepository`'s `sessionsRoot`). [_now]
  /// supplies the timestamp [arm] slugs from; injectable for deterministic
  /// tests. [_bootRecoveryPollInterval] paces [runBootRecovery]'s wait for
  /// the salvage render to finish before it moves the bundle; injectable so
  /// tests interleave against the wait without real 200ms sleeps.
  /// [_bootRecoveryRenderTimeout] bounds that wait (default
  /// [defaultBootRecoveryRenderTimeout]) so a wedged render can never park
  /// boot recovery — and [arm]'s render-poll refusal — forever.
  /// [_owedRenderInterval] is the first wait before a render that gave way to
  /// an opening session is tried again ([resumeRender]).
  ///
  /// [_storageIo] makes the engine's digest and directory sync, without an
  /// engine; it is called on a background isolate too, so it must be a
  /// top-level or static function. The composition root passes the native
  /// one. [_partBytes] is the size of the parts a
  /// take from before #1198 is converted into (tests pass small sizes).
  /// [_bootId] reads this boot's kernel id, which decides how far recovery
  /// trusts a take's files. The composition root supplies it. An empty id
  /// trusts only the checkpoint. [_log] receives one line for each
  /// finalize or salvage that does not finish, saying why (#1842), and for
  /// each arm snapshot a start puts back (#1853). [_cacheRoot] resolves the
  /// app's cache folder on internal storage, where [remadeSound] keeps its
  /// files; without one every remade sound fails.
  new({
    required this._engine,
    required this._exportsRoot,
    required this._guards,
    required this._storageIo,
    required this._bootId,
    this._now = DateTime.now,
    this._bootRecoveryPollInterval = const Duration(milliseconds: 200),
    this._bootRecoveryRenderTimeout = defaultBootRecoveryRenderTimeout,
    this._owedRenderInterval = const Duration(seconds: 5),
    this._reserveBytes,
    this._partBytes = RecordedPartWriter.defaultPartBytes,
    this._log,
    this._cacheRoot = _noCacheRoot,
  });

  final AudioEngine _engine;
  final Future<String> Function() _exportsRoot;
  final DateTime Function() _now;
  final Duration _bootRecoveryPollInterval;
  final Duration _bootRecoveryRenderTimeout;
  final Duration _owedRenderInterval;
  final StorageIo Function() _storageIo;
  late final StorageIo _io = _storageIo();
  final int _partBytes;
  final String Function() _bootId;
  final void Function(String message)? _log;
  final Future<String> Function() _cacheRoot;

  static Future<String> _noCacheRoot() async =>
      throw const FileSystemException('no cache folder');

  /// How long a take runs with nothing happening (no press, no transport
  /// change, no edit, no input above the playing level) before it stops on
  /// its own, keeping everything recorded (#1767, owner's call). A take left
  /// running with nobody at the console recorded 4.5 GB an hour (#1747).
  static const Duration idleStopAfter = Duration(minutes: 20);

  /// The longest a take runs (#1767): the rendered stereo master at 48 kHz
  /// fills one file on a FAT32 stick (4 GiB less one byte, header included)
  /// at 3 h 6 min (#1747, #1794), and the engine never lets a take run past
  /// what that stem can hold in one, whatever the rate: a stereo take at
  /// 96 kHz stops at 93 min. `test_perf_longest_take_fits_one_fat32_file`
  /// (the engine's native tests) checks every file a take renders.
  static const Duration longestTake = Duration(hours: 3);

  /// The app's one guard table (accepted behaviour 6.12). A take holds a
  /// `capture` guard from the commit of [arm] until it is finalized or its
  /// failed arm is cancelled, so a device change, a calibration, a session
  /// apply or a shutdown sees it at their own commits, and [arm] itself is
  /// refused while one of them is in flight.
  final GuardRegistry _guards;
  OperationGuard? _captureGuard;

  final StreamController<PerformanceArmRefusal> _armRefusals =
      StreamController<PerformanceArmRefusal>.broadcast();

  /// Every refused [arm], with why: a take finalizing or recovering, a render
  /// in progress, or the guard table. The recorder cubit listens and says why
  /// (#1633).
  Stream<PerformanceArmRefusal> get armRefusals => _armRefusals.stream;

  /// The work in flight that refuses [arm] right now, or null when none
  /// does: a take finalizing or recovering, a render in progress, then a
  /// take whose delivery is still held ([holdArm]).
  PerformanceArmBusy? get armBusy {
    // From the Stop on, which writes the loops before the take ends.
    if (_finalizesInFlight > 0 ||
        _status == PerformanceCaptureStatus.finalizing) {
      return PerformanceArmBusy.finalizing;
    }
    if (_rendersAsked) return PerformanceArmBusy.rendering;
    if (_armHolds > 0) return PerformanceArmBusy.finalizing;
    return null;
  }

  /// Open [holdArm] holds; [arm] refuses while above zero.
  int _armHolds = 0;

  /// Keeps [arm] refused, as a take still being saved, until the returned
  /// hold is released (#1638). A finished take's delivery does not end with
  /// its finalize and stem render: the app still writes its DAW project
  /// into the bundle. A take armed in that window would be overwritten by
  /// the delivery that follows, so the app holds the gate from the take's
  /// finalize until it has delivered it, and every control, pedal and MIDI
  /// included, is refused alike.
  PerformanceArmHold holdArm() {
    _armHolds++;
    return PerformanceArmHold._(() => _armHolds--);
  }

  /// What the Storage page and the recorder name a take by.
  static const String capturePurpose = 'recording';

  /// Free bytes above [minimumFreeBytesToArm] at which a take still warns
  /// that the disk is low. A warning only: the engine stops the take.
  static const int lowDiskThresholdBytes = 500 * 1024 * 1024;

  /// Bytes every take leaves free on the exports volume (#1198): the engine
  /// stops a take at the last whole frame above it. Null means no budget, so
  /// a take stops only when a write fails. The app passes Internal's storage
  /// reserve.
  final int? _reserveBytes;

  /// The shortest take [minimumFreeBytesToArm] must leave room for.
  static const Duration minimumTake = Duration(seconds: 10);

  /// Free bytes the exports volume needs before a take may start: the
  /// reserve, the engine's allowance, and [minimumTake] of every stream the
  /// arm would capture (the master, each monitored input as heard, and every
  /// input and instrument raw, as the engine reports them) at the current
  /// sample rate, with one part header each.
  /// Arming below this would start a take the reserve stops at once. When
  /// the engine reports nothing to capture, a stereo master is assumed.
  int get minimumFreeBytesToArm => minimumFreeBytesToArmAt();

  /// [minimumFreeBytesToArm] for a take armed under [root] (see [arm]): a
  /// take on a removable volume keeps no reserve (#1177), so only the
  /// allowance and [minimumTake] count there.
  int minimumFreeBytesToArmAt({String? root}) {
    final reserve = root == null ? (_reserveBytes ?? 0) : 0;
    final snapshot = _engine.snapshot();
    final rate = snapshot.sampleRate > 0 ? snapshot.sampleRate : 48000;
    final streams = snapshot.perfCaptureStreams > 0
        ? snapshot.perfCaptureStreams
        : 1;
    final frameBytes = snapshot.perfCaptureFrameBytes > 0
        ? snapshot.perfCaptureFrameBytes
        : 2 * 4;
    return reserve +
        PerfTarget.allowanceBytes +
        streams * PerfTarget.partHeaderBytes +
        rate * minimumTake.inSeconds * frameBytes;
  }

  /// Called with the hidden directory a delete is about to remove, so a
  /// test can see that the take left the listing before any file went.
  @visibleForTesting
  static void Function(String doomed)? debugBeforeDeleting;

  /// Fires when [listCaptures] would answer something else: a take was
  /// finalized, recovered, renamed, deleted or discarded, its stems began to
  /// render again or ended, or it got or lost its DAW project. Nobody has to
  /// read the list on a timer.
  ///
  /// The engine does not say when a render ends, so it is polled.
  Stream<void> get capturesChanged => _capturesChanged.stream;

  final StreamController<void> _capturesChanged =
      StreamController<void>.broadcast();

  void _notifyCapturesChanged() {
    if (!_capturesChanged.isClosed) _capturesChanged.add(null);
    _wakeTakeWork();
  }

  /// Whether nothing is recorded, finalized or rendered now, so that the
  /// listening copies and the remade sounds may be made.
  bool _mayWorkOnTakes() =>
      _armedDir == null &&
      !_armInFlight &&
      _finalizesInFlight == 0 &&
      !_held &&
      renderProgress.done;

  /// Whether [bytes] can be written at [path] and leave what a new take needs.
  bool _hasRoomBesideTake(String path, int bytes) {
    final free = volumeSpace(path)?.freeBytes;
    // A platform that cannot answer must not be read as "no space".
    return free == null ||
        free - bytes >= minimumFreeBytesToArm + lowDiskThresholdBytes;
  }

  void _wakeTakeWork() {
    _listeningCopies.wake();
    _remadeSounds.wake();
  }

  void _interruptTakeWork() {
    _listeningCopies.interrupt();
    _remadeSounds.interrupt();
  }

  late final ListeningCopies _listeningCopies = ListeningCopies(
    engine: _engine,
    takes: listCaptures,
    folder: listeningDirName,
    hasCopy: (take) => _listeningCopyOf(take.path, take.parts).isNotEmpty,
    mayWork: _mayWorkOnTakes,
    hasRoom: _hasRoomBesideTake,
    onMade: () {
      if (!_capturesChanged.isClosed) _capturesChanged.add(null);
    },
    onFailed: (take, why) =>
        _warn(take.path, 'has no listening copy: ${why.name}'),
    poll: _bootRecoveryPollInterval,
  );

  /// From now on, gives every finished take without a listening copy (SEG-350)
  /// one, the newest first: the main output at the loudness of other songs,
  /// which [listeningParts] then answers. The takes stay as they were played.
  ///
  /// It works while nothing is recorded, finalized or rendered, also while
  /// loops play. An [arm] stops it and never waits for it, and it takes no
  /// space that a new take needs. To call once, after [runBootRecovery].
  void makeListeningCopies() => _listeningCopies.start();

  late final RemadeSounds _remadeSounds = RemadeSounds(
    engine: _engine,
    folder: () async => '${await _cacheRoot()}/$remadeDirName',
    mayWork: _mayWorkOnTakes,
    hasRoom: _hasRoomBesideTake,
    now: _now,
    onFailed: (dir, why) =>
        _warn(dir, 'has no remade sound of a track: ${why.name}'),
    poll: _bootRecoveryPollInterval,
  );

  /// The folder in the app's cache folder that holds the remade sounds. The
  /// app empties it when it starts.
  static const String remadeDirName = 'remade';

  /// A track of [take] as it was heard, but through the pedals of [remake]
  /// (SEG-349): puts the sound in the queue when it is not there, and says how
  /// far it is. The take stays as it was played, and asking for the same sound
  /// again never begins it again.
  ///
  /// [owner] is whoever waits for it. Another sound of the track that only
  /// that owner waits for is given up, so one that wants two at once asks as
  /// two owners. No other sound is ever stopped.
  ///
  /// One is made at a time, while nothing is recorded, finalized or rendered,
  /// also while loops play. An [arm] stops it and never waits for it, and it
  /// takes no space that a new take needs. One that failed or had no room is
  /// tried again when it is asked for a few seconds later, or once a take was
  /// recorded, rendered, renamed or deleted. The sounds asked for longest ago
  /// are removed when all take more than 2 GB, and a take's when it is deleted.
  RemadeSound remadeSound(
    CaptureSummary take,
    TrackRemake remake, {
    required String owner,
  }) => _remadeSounds.ask(take, remake, owner: owner);

  /// Tells [capturesChanged] once the render in the slot has ended, or has
  /// left the slot to another take's.
  Future<void> _watchRender() async {
    final dir = _renderDir;
    while (!_disposed && _renderDir == dir && rendering) {
      await Future<void>.delayed(_bootRecoveryPollInterval);
    }
    _notifyCapturesChanged();
  }

  /// What a guard refusal names a recording's delete by.
  static const String deletePurpose = 'deleting a recording';

  /// The purpose a rename holds its guard under.
  static const String renamePurpose = 'renaming a recording';

  /// The suffix a take's directory takes while [deleteCapture] removes it:
  /// a hidden sibling the listing skips and the next boot finishes.
  static const String deletingSuffix = '.deleting';

  /// The `exports/` root new bundles are created under.
  ///
  /// Public so a caller can ask about the volume a capture WOULD land on
  /// before [arm] creates anything on it — the free-space gate in
  /// `PerformanceRecorderCubit` needs a path to measure while still idle, and
  /// [armedDirectory] is necessarily null at that point (#640).
  Future<String> exportsRoot() => _exportsRoot();

  final StreamController<PerformanceCaptureStatus> _statusController =
      StreamController<PerformanceCaptureStatus>.broadcast();
  PerformanceCaptureStatus _status = PerformanceCaptureStatus.idle;

  /// The current capture directory, or `null` when not armed.
  String? _armedDir;
  PerformanceArmSnapshot? _armSnapshot;

  /// Reads the pedals as they are now, for the take that is armed.
  PerformanceChains Function() _chains = PerformanceChains.new;

  /// When the current capture was armed, or `null` when not armed. Backs
  /// [disarm]'s double-press guard (D-PEDAL/D-GUARD).
  DateTime? _armedAt;

  /// Whether an [arm] call is currently in flight (past its entry gate but
  /// not yet resolved either way). Backs [arm]'s overlapping-arm refusal:
  /// two arms passing the entry gate together can resolve the SAME slugged
  /// directory (the collision loop is synchronous, the create is not), after
  /// which the loser's re-check cleanup would delete the winner's just-armed
  /// live capture directory out from under the engine's drain thread.
  bool _armInFlight = false;
  Completer<void>? _armFinished;

  /// The number of finalize passes ([_finalize]) currently in flight; [arm]
  /// refuses while it is above zero. A count, not a flag: finalizes can
  /// overlap entirely within the documented API (a boot-salvage
  /// [recoverCapture] mid-conversion while a live [disarm] finalizes its own
  /// directory), and a bool would let whichever finishes first reopen
  /// [arm]'s gate while the other is still mid-flight. Boot-salvage also
  /// finalizes with no armed directory at all, which is why [_armedDir]
  /// alone cannot cover this window.
  int _finalizesInFlight = 0;

  /// A disarm within this window of the matching arm is ignored — the arm
  /// and disarm gestures are easy to fat-finger back to back on the same
  /// control (a toolbar click, or a pedal long-press that fires again before
  /// the performer releases the footswitch).
  static const Duration disarmGuardWindow = Duration(seconds: 1);

  /// The sidecar manifest filename within a capture directory.
  static const String manifestName = 'performance.json';

  /// The directory under the exports root that [runBootRecovery] moves
  /// silently salvaged captures into, each keeping its own timestamped slug
  /// (`recovered/perf-YYYYMMDD-HHMMSS/`) so the take stays discoverable by
  /// name until a browsing UI exists for it.
  ///
  /// The same constant as [reservedRecoveredDirName]: [renameCapture]'s slug
  /// validation refuses the name, since a take renamed onto it would BE this
  /// area, adopted by future salvages.
  static const String recoveredDirName = reservedRecoveredDirName;

  /// Captures the last [runBootRecovery] tried and could not finalize (a
  /// damaged sidecar, too little space to convert a take from before #1198,
  /// a failed write). Each stays where it is with every file kept and is
  /// tried again at the next start; the app tells the player it could not be
  /// recovered.
  List<String> get unrecoveredTakes => List.unmodifiable(_unrecovered);
  final List<String> _unrecovered = [];

  /// The provenance stamp inside every recovered bundle: epoch
  /// milliseconds as text, written on the SOURCE bundle immediately before
  /// the move's rename so the rename carries it atomically — a bundle can
  /// never exist in the recovered area without its stamp, and a crash before
  /// the rename just re-stamps on that boot's retry. It records when the
  /// salvage moved the bundle in. Nothing ages or deletes a recovered
  /// bundle: recovered audio is kept until the user removes it (owner
  /// decision, #1198).
  static const String recoveredAtStampName = '.recovered-at';

  /// The marker file [runBootRecovery] drops inside a bundle before
  /// salvaging it, and removes only after the bundle lands under
  /// [recoveredDirName]. Finished takes ALSO live finalized in the exports
  /// root (a capture's directory is its final bundle location), so a
  /// finalized sidecar alone cannot distinguish "salvage output stranded by
  /// a crash or render timeout before its move" from a take the user
  /// deliberately kept — the marker is what makes the boot-time sweep safe
  /// to run.
  static const String recoveryMarkerName = '.boot-recovery';

  /// The file a salvage writes in a bundle before its finalize and stem
  /// render begin, and removes once they (the render included, however long
  /// it outlives the wait) have ended (#1747): how many salvages of the
  /// bundle have begun without ending. Found at the next start, it says the
  /// app stopped while that salvage ran (it ran the console out of memory,
  /// crashed, was restarted, or the power went).
  static const String recoveryAttemptName = '.boot-recovery-attempt';

  /// The mark that a bundle's salvage did not finish and is not started
  /// again at boot (#1747): the app stopped during two salvages of it in a
  /// row (one is tried again: a restart or a power cut also stops one). The
  /// bundle and its files are kept and counted in [unrecoveredTakes];
  /// [retryUnrecovered] clears the mark and gives it one more salvage.
  /// Without it, a salvage that kills the app is run by every start, and the
  /// app never stays up.
  static const String recoveryFailedName = '.boot-recovery-failed';

  /// Default for the ctor's `bootRecoveryRenderTimeout`: how long one
  /// salvage's stem render may run before [runBootRecovery] gives up
  /// waiting and keeps the bundle where it is (marker intact, for the next
  /// boot's sweep). Generous — a real render is minutes at the very worst —
  /// because expiring early merely defers the move, while a wedged render
  /// with NO bound would park the boot-recovery call forever.
  ///
  /// This bounds only the salvage *loop*, not [arm]'s render-poll refusal:
  /// after a timeout the engine may genuinely still be rendering, so [arm]
  /// stays refused (and the app keeps its busy flag up) until
  /// [renderProgress] actually reports done — anything else would re-enable
  /// a control whose every press is silently eaten. The loop also stops
  /// after a timeout rather than salvaging the next capture: the engine has
  /// one global render slot, and a sibling finalized while it is squatted
  /// would get no stems yet look fully recovered.
  static const Duration defaultBootRecoveryRenderTimeout = Duration(
    minutes: 10,
  );

  /// The sidecar key that marks a take converted from raw streams (#1078):
  /// its parts are sealed and kept exactly as recorded, so finalize does not
  /// bring its streams to one length as it does for a take the drain wrote.
  static const String convertedFromRawKey = 'converted_from_raw';

  /// The arm-time snapshot's own file, written immediately at [arm] so it
  /// survives a crash before [disarm]'s finalize ever merges it into
  /// [manifestName] (which the drain thread keeps rewriting with only its own
  /// native fields while armed). Deleted once finalize folds it in.
  static const String _armSnapshotFileName = 'arm-snapshot.json';

  /// The disarm-time snapshot's own file, from the stop of a take until its
  /// finalize, which waits for the loops the engine has still to write. A cut
  /// in between keeps the tempo and the loops of the take's end.
  static const String _disarmSnapshotFileName = 'disarm-snapshot.json';

  /// Total and free bytes of the volume holding [path], or `null` when the
  /// platform cannot answer.
  ///
  /// A capture re-checks the volume it is filling, and used to do it by running
  /// `df` — which forks the whole app, twelve times a minute, for the length
  /// of a take. On the appliance that is milliseconds of `mmap_lock` held for
  /// write while a 1.7 GB address space's page tables are copied, with the
  /// real-time audio thread asleep behind it (#806). The engine answers the
  /// same question with a `statvfs` and no child process. The Storage page
  /// reads Internal capacity through this same call (#1177).
  CaptureVolumeSpace? volumeSpace(String path) =>
      _engine.volumeSpace(path)?.toRepo;

  /// The repository-owned capture phase, replaying the current value to a new
  /// listener before live updates (mirrors `LooperRepository.looperState`).
  Stream<PerformanceCaptureStatus> get captureStatus async* {
    yield _status;
    yield* _statusController.stream;
  }

  /// The directory of the in-progress capture, or `null` when not armed.
  String? get armedDirectory => _armedDir;

  /// The directory of the last take armed, kept once it has ended; null
  /// before the first of this run.
  String? get lastTake => _lastTake;
  String? _lastTake;

  /// The offline renderer's current progress — dry stems (part 7), wet
  /// (FX-applied) stems, and the reconstructed master bus (both part 8) all
  /// run within the same render session, so one progress value covers all of
  /// them. A pure passthrough poll, the same on-demand convention
  /// `EngineSnapshot`'s own perf fields use. Done at 100 percent, not failed,
  /// when no render has ever been started (or the most recent one already
  /// finished and nothing new has started since). Where it was while it is held
  /// ([holdRender]).
  StemRenderProgress get renderProgress => switch (_renderHeldAt) {
    null => _engine.renderPoll().toRepo,
    final percent => (done: false, progressPercent: percent, failed: false),
  };

  /// Whether a session opens ([holdRender]): nothing is rendered meanwhile.
  bool _held = false;

  /// How far the render that waits for [resumeRender] was, in percent; null
  /// when none does.
  int? _renderHeldAt;

  /// The takes whose held render is owed until they have their stems.
  final Set<String> _owed = {};

  /// Whether the render that runs is a later try for an owed take. It gives way
  /// to a new take and to any other render, and is tried again after them.
  bool _retrying = false;

  /// Whether a render runs that is not such a later try: one to wait for.
  bool get _rendersAsked => !renderProgress.done && !_retrying;

  /// Stops the render that runs, if one does, and the work on finished takes,
  /// and lets none begin: they give back the memory that the loops of a session
  /// that opens may need (SEG-288). To everyone else the render runs on;
  /// [resumeRender] does it again from its start.
  void holdRender() {
    if (_held) return;
    final progress = renderProgress;
    _held = true;
    _interruptTakeWork();
    if (progress.done) return;
    _engine.renderCancel();
    _renderHeldAt = progress.progressPercent;
  }

  /// Ends [holdRender]. Begins what it stopped again, until the take has its
  /// stems: with the session open there may still be too little memory for
  /// them. Nothing is begun when the render had ended before it was stopped.
  void resumeRender() {
    if (!_held) return;
    _held = false;
    final dir = _renderDir;
    final waits = _renderHeldAt != null;
    _renderHeldAt = null;
    if (waits && dir != null && !stemsRendered(dir)) {
      final retried = _retrying;
      _retrying = false;
      _retrying = _beginRender(dir) && retried;
      _owe(dir);
    }
    _wakeTakeWork();
  }

  void _stopRetry() {
    if (!_retrying) return;
    _retrying = false;
    _engine.renderCancel();
  }

  void _owe(String dir) {
    if (_owed.add(dir)) unawaited(_renderOwed(dir));
  }

  /// The take in [dir] is in [target] now, and so is what it is owed.
  void _owedMoved(String dir, String target) {
    if (_owed.remove(dir)) _owe(target);
  }

  /// Renders the take in [dir] again, each time after a longer wait, until it
  /// has its stems or is gone, or its render is cancelled.
  Future<void> _renderOwed(String dir) async {
    var wait = _owedRenderInterval;
    while (true) {
      while (!_disposed && _renderDir == dir && rendering) {
        await Future<void>.delayed(_bootRecoveryPollInterval);
      }
      if (_disposed || !_owed.contains(dir)) return;
      if (!_isDirectory(dir) || stemsRendered(dir)) break;
      _warn(dir, 'stems not rendered yet: tried again in ${wait.inSeconds} s');
      await Future<void>.delayed(wait);
      if (wait < _owedRenderLongest) wait *= 2;
      if (!_disposed &&
          _owed.contains(dir) &&
          !_held &&
          _armedDir == null &&
          !_armInFlight &&
          armBusy == null &&
          !rendering &&
          !stemsRendered(dir)) {
        _retrying = _beginRender(dir);
      }
    }
    _owed.remove(dir);
  }

  static const Duration _owedRenderLongest = Duration(minutes: 5);

  void _cancelRender() {
    _renderHeldAt = null;
    _retrying = false;
    _owed.remove(_renderDir);
    _engine.renderCancel();
  }

  /// Every track's render outcome discovered so far: all of them once the
  /// stems are written, which the tracks finish together (#1747). `succeeded`
  /// reflects both that track's dry AND wet
  /// stem (either failing marks the track failed). A per-track failure does
  /// not mean the render as a whole failed (partial success); check
  /// `succeeded` per entry.
  List<StemRenderStatus> get renderTrackStatuses => [
    for (final status in _engine.renderTrackStatuses()) status.toRepo,
  ];

  /// The in-progress capture's elapsed time and overrun flag, read from the
  /// engine snapshot's own `perfFrames`/`perfOverruns`/
  /// `perfZeroFilledFrames` fields — meaningful only while armed; reads as
  /// zero/`false` otherwise, mirroring those fields' own at-rest defaults.
  /// Poll-on-demand, the same convention [renderProgress] uses, so a UI
  /// driving an elapsed-time readout ticks this itself rather than this
  /// repository owning a second internal timer.
  ({
    Duration elapsed,
    bool overrun,
    bool selfStopped,
    PerfStopReason stopReason,
  })
  get captureProgress {
    final snapshot = _engine.snapshot();
    final sampleRate = snapshot.sampleRate > 0 ? snapshot.sampleRate : 48000;
    return (
      elapsed: Duration(
        microseconds: snapshot.perfFrames * 1000000 ~/ sampleRate,
      ),
      // Either kind of hole counts. `perfOverruns` is only the frames the
      // audio thread could not enqueue; `perfZeroFilledFrames` is the silence
      // the drain actually wrote into the take, whatever its cause. #710's
      // takes had audible flickers with the first still reading zero, which
      // is how a glitched capture finalized claiming it was clean.
      overrun: snapshot.perfOverruns > 0 || snapshot.perfZeroFilledFrames > 0,
      // The drain thread died on a failed write. Carried alongside the
      // progress the UI already polls rather than on a second channel, so the
      // app learns about it at tick rate instead of not at all (#652).
      selfStopped: snapshot.perfStopped,
      // Why it stopped (#1198): a failed write, the reserve, or the storage
      // falling behind. Set before the engine publishes the stop.
      stopReason: snapshot.perfStopReason.toRepo,
    );
  }

  void _setStatus(PerformanceCaptureStatus status) {
    if (status == PerformanceCaptureStatus.armed) _lastTake = _armedDir;
    _status = status;
    if (!_statusController.isClosed) _statusController.add(status);
    _wakeTakeWork();
  }

  /// Sets the capture policy the next [arm] freezes for its take (accepted
  /// design, Performance recording): `false` (the default) leaves the final
  /// output volume and mute out of the take; `true` (Follow output volume)
  /// applies the selected destination's level and mute. Mono, Balance,
  /// hardware master gain and limiter remain outside either capture. A
  /// running take keeps the policy it was armed with.
  EngineResult setFollowOutput({required bool follow}) =>
      _engine.setPerfFollowOutput(follow: follow).toRepo;

  /// Arms performance-recording capture: resolves a new collision-free
  /// `{exportsRoot}/perf-YYYYMMDD-HHMMSS/` bundle directory, takes the
  /// arm-time settled-lane snapshot (mid-overdub lanes marked deferred, never
  /// blocking on them), and arms the engine's capture taps into it.
  ///
  /// Idempotent — calling this while already armed is a no-op success,
  /// mirroring `EnginePerformanceCapture.perfArm`'s own idempotency (the
  /// original session keeps draining into its original directory). A second
  /// arm overlapping one still in flight is a no-op success too: it is the
  /// same press arriving twice. [chains]
  /// supplies the lane/monitor effect chains and master-limiter state the
  /// engine snapshot alone cannot read back (see [PerformanceChains]), and
  /// [names] what the player calls each track and input
  /// ([PerformanceNames]). Both are read as the capture starts, after the
  /// loops were written: the player can change them until then.
  ///
  /// Refused with [EngineResult.notReady] while a take finalizes or
  /// recovers, or a render is in flight (#671), and when the guard table
  /// refuses the take at its commit: arming then would yank that
  /// in-progress finalize/render out from under whoever is watching it (the
  /// render's result dialog). Every such refusal is
  /// published on [armRefusals] with its reason, so the player is told why
  /// whichever control was pressed (#1633).
  ///
  /// [root] puts this take's bundle under another directory than the
  /// constructor's `exportsRoot` (a USB volume's `Segno/Performances`, #1177);
  /// [armedDirectory] stays the truth of where it went. [scope] is where the
  /// take's `capture` guard is held, so the guard table can refuse an eject
  /// or a copy on that volume while it records: a removable [root] must come
  /// with that volume's scope. [drive] is that volume: Internal remembers the
  /// take until it is finalized there, so a take the drive is pulled under,
  /// or that a power cut ends, is finished when the same drive comes back
  /// ([recoverDriveTakes]).
  Future<EngineResult> arm({
    PerformanceChains Function() chains = PerformanceChains.new,
    PerformanceNames Function() names = PerformanceNames.new,
    String? root,
    GuardScope scope = const GuardScope.internal(),
    RecordingDrive? drive,
  }) async {
    // A take being finalized still owns its directory until the finalize
    // returns: that is a take being saved, not the same press arriving
    // twice, so it is refused and said like the rest (#1638).
    if (_status == PerformanceCaptureStatus.finalizing) {
      return _refuseArm(
        const PerformanceArmBusyRefusal(PerformanceArmBusy.finalizing),
      );
    }
    if (_armedDir != null || _armInFlight) return EngineResult.ok;
    final busy = armBusy;
    if (busy != null) return _refuseArm(PerformanceArmBusyRefusal(busy));
    _armInFlight = true;
    _interruptTakeWork();
    _stopRetry();
    final finished = Completer<void>();
    _armFinished = finished;
    try {
      return await _armGated(
        chains,
        names,
        root: root,
        scope: scope,
        drive: drive,
      );
    } finally {
      _armInFlight = false;
      _armFinished = null;
      finished.complete();
      _wakeTakeWork();
    }
  }

  /// Publishes [refusal] on [armRefusals] and answers the refused [arm].
  EngineResult _refuseArm(PerformanceArmRefusal refusal) {
    _armRefusals.add(refusal);
    return EngineResult.notReady;
  }

  /// The body of [arm] past its entry gate; runs with [_armInFlight] held.
  Future<EngineResult> _armGated(
    PerformanceChains Function() currentChains,
    PerformanceNames Function() currentNames, {
    required String? root,
    required GuardScope scope,
    required RecordingDrive? drive,
  }) async {
    // Found before the commit point below, which no await may follow.
    final notes = drive == null ? null : await _driveTakesRoot();
    final under = root ?? await _exportsRoot();
    final base = performanceSlug(_now());
    var slug = base;
    var dir = '$under/$slug';
    var suffix = 1;
    while (Directory(dir).existsSync()) {
      slug = '$base-$suffix';
      dir = '$under/$slug';
      suffix++;
    }
    await _createDurably(dir);

    final (snapshot, written) = await _writeSettledLoops(dir, atDisarm: false);
    final chains = currentChains();
    final names = currentNames();
    final tracks = _describeLanes(
      snapshot,
      written,
      chains: chains,
      names: names.tracks,
    );
    final armSnapshot = PerformanceArmSnapshot(
      // The master loop phase at arm is no longer recorded here: it was
      // sampled on the control thread BEFORE lane export and manifest I/O, an
      // unbounded gap before the capture's frame 0, so it was race-stale
      // (#262). The renderer reads the exact phase from events.log's
      // LE_PLOG_PERF_ARMED fact instead, and nothing else consumed it.
      masterGain: snapshot.masterGain,
      limiterEnabled: chains.limiterEnabled,
      limiterCeiling: chains.limiterCeiling,
      latencyOffsetFrames: snapshot.recordOffsetFrames,
      // The capture policy (slice 3b) the engine freezes for this take. The
      // destination it captures and that destination's facts are filled in
      // after the arm below, from the engine's own frozen choice.
      followOutput: snapshot.perfFollowOutput,
      // The engine tempo at the arm instant, verbatim (0 = unset, matching
      // the session manifest's own sentinel). The crash-salvage fallback
      // only — the disarm snapshot re-reads it authoritatively, because
      // D6's tempo lock may not even have engaged yet this early (#281).
      tempoBpm: snapshot.tempoBpm,
      tracks: tracks,
      inputNames: {
        for (final MapEntry(:key, :value) in names.inputs.entries)
          if (value.trim().isNotEmpty) key: value.trim(),
      },
      monitors: _monitorsJson(chains),
      // The bus stages (FX v3, R20/R3): recorded so a replay can rebuild the
      // whole four-stage rig, bypass state included.
      trackChains: chains.trackChains,
      outputChains: chains.outputChains,
    );
    // Re-checked here, not just at entry: the awaits above suspend this arm,
    // and a boot-salvage ([recoverCapture]) starting inside that window
    // raises [_finalizesInFlight] too late for the entry gate to see — the
    // resumed arm would clobber the in-progress salvage. The same refusal as
    // the entry gate's; the just-created directory is discarded, exactly like
    // the failed-perfArm path below (#671).
    final busy = armBusy;
    if (_armedDir != null || busy != null) {
      // Ownership-checked belt to [_armInFlight]'s braces: never delete the
      // live armed capture directory (the drain thread is writing into it) —
      // only this call's own still-unclaimed one.
      if (dir != _armedDir) {
        final created = Directory(dir);
        if (created.existsSync()) created.deleteSync(recursive: true);
      }
      return busy == null
          ? EngineResult.ok
          : _refuseArm(PerformanceArmBusyRefusal(busy));
    }

    // The commit point (accepted behaviour 6.12): the guard is taken here,
    // after every await of this arm, never when a control was pressed.
    try {
      _captureGuard = _guards.enter(
        GuardKind.capture,
        scope,
        purpose: capturePurpose,
      );
    } on GuardRefused catch (refusal) {
      final created = Directory(dir);
      if (created.existsSync()) created.deleteSync(recursive: true);
      return _refuseArm(PerformanceArmGuardRefusal(refusal));
    }

    // The take's identity (#1198): random, minted before any audio exists,
    // and written into every part's `sgno` chunk by the drain.
    final takeId = _mintTakeId();
    final driveTake = drive == null || notes == null
        ? null
        : _rememberDriveTake(notes, drive, _hex(takeId), dir);
    // The reserve is Internal's (#1198); a removable volume keeps none
    // (#1177), so a take there stops only when its writes fail.
    final result = _engine
        .perfArm(
          PerfTarget(
            captureDir: dir,
            takeId: takeId,
            mirrorDir: driveTake?.directory,
            reserveBytes: root == null ? _reserveBytes : null,
            idleStopSeconds: idleStopAfter.inSeconds,
            maxSeconds: longestTake.inSeconds,
          ),
        )
        .toRepo;
    if (!result.isOk) {
      _releaseCaptureGuard();
      driveTake?.forget();
      final created = Directory(dir);
      if (created.existsSync()) created.deleteSync(recursive: true);
      return result;
    }

    // perfArm queues the callback command. Claim its directory immediately:
    // the callback may begin draining before this future observes its frozen
    // facts, and a later I/O error must never leave that live capture hidden
    // behind an idle repository. The native disarm contract also cancels a
    // pending arm; a failed disarm retains ownership for retry.
    _armedDir = dir;
    _armedDriveTake = driveTake;
    try {
      final armWait = Stopwatch()..start();
      var armed = _engine.snapshot();
      while (!armed.isPerfArmed &&
          armWait.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        armed = _engine.snapshot();
      }
      if (!armed.isPerfArmed || armed.perfCaptureMask == 0) {
        return await _cancelFailedArm(EngineResult.device);
      }

      // The captured destination and its facts, read AFTER the arm: the
      // engine picks the destination inside le_perf_arm from the output gate
      // as it stands then, and the lane export above ran before that. This
      // gap also made the old `clockFrame` anchor race-stale (#262). Taking
      // the destination from the pre-arm
      // snapshot would let the manifest name one destination while the take
      // captured another, and the offline render replays the level rides of
      // whichever the manifest names.
      final captureBus = armed.perfCaptureBus;
      if (captureBus < 0) {
        return await _cancelFailedArm(EngineResult.device);
      }
      final outputChain = _engine.outputFxSnapshot(bus: captureBus);
      if (outputChain.effects.any(
        (effect) =>
            effect.type != 0 &&
            TrackEffectType.fromCode(effect.type) == TrackEffectType.none,
      )) {
        return await _cancelFailedArm(EngineResult.invalid);
      }
      final finalArm = armSnapshot.withCapture(
        followOutput: armed.perfFollowOutput,
        captureBus: captureBus,
        captureMask: armed.perfCaptureMask,
        outputEnabledMask: armed.perfOutputEnabledMask,
        outputLevel: armed.perfOutputLevel,
        outputMuted: armed.perfOutputMuted,
        outputEffects: [
          for (final effect in outputChain.effects)
            EffectSnapshot(
              BuiltInEffect(
                type: TrackEffectType.fromCode(effect.type),
                params: effect.params,
                enabled: effect.enabled,
              ).toJson(),
            ),
        ],
        outputChainEnabled: outputChain.chainEnabled,
      );
      _armSnapshot = finalArm;
      _chains = currentChains;
      // A pre-arm snapshot cannot truthfully name the callback-selected output
      // or policy. Write only the settled facts, then atomically publish them;
      // a crash or failed write leaves no misleading salvage snapshot. Keep
      // live ownership and the in-memory snapshot if publication fails, so a
      // later disarm can still stop and finalize this take.
      // The pending file is ignored by salvage, and [_replaceFile] removes
      // it when the write fails.
      try {
        await _replaceFile(
          '$dir/$_armSnapshotFileName',
          '.pending',
          (pending) =>
              pending.writeAsString(jsonEncode(finalArm.toJson()), flush: true),
        );
      } on Object {
        // The capture remains live and owned even though publication failed;
        // expose it now, with no gesture guard on the stop retry.
        _armedAt = null;
        _setStatus(PerformanceCaptureStatus.armed);
        rethrow;
      }
      // In place either way: a failed sync leaves a snapshot that a pulled
      // drive may not keep, and the finalized manifest carries it anyway.
      _syncRenamed(dir, '$dir/$_armSnapshotFileName');
      _armedAt = _now();
      _setStatus(PerformanceCaptureStatus.armed);
      return EngineResult.ok;
    } catch (_) {
      // Snapshot/getter failures before the armed state is published still
      // have a live native owner. Stop it through the same pending-safe
      // contract; if that fails, expose ownership for a later disarm retry.
      // Once armed was published, a failed atomic file write keeps the
      // in-memory final snapshot and capture for disarm/finalize instead.
      if (_armedDir == dir && _status != PerformanceCaptureStatus.armed) {
        await _cancelFailedArm(EngineResult.device);
      } else if (_armedDir == dir) {
        // This was an arm failure, not a second user tap. An immediate
        // disarm must be allowed through the gesture guard to stop it.
        _armedAt = null;
      }
      rethrow;
    }
  }

  Future<EngineResult> _cancelFailedArm(EngineResult reason) async {
    EngineResult stopped;
    try {
      stopped = _engine.perfDisarm().toRepo;
    } catch (_) {
      _armedAt = null;
      _setStatus(PerformanceCaptureStatus.armed);
      rethrow;
    }
    if (stopped.isOk) {
      // Not a take the player was told of: never finished as one.
      _armedDriveTake?.forget();
      _armedDriveTake = null;
      _armedDir = null;
      _armSnapshot = null;
      _armedAt = null;
      if (_status != PerformanceCaptureStatus.idle) {
        _setStatus(PerformanceCaptureStatus.idle);
      }
      try {
        // Or the next arm is refused, and a device change would wait for the
        // files with the sound off.
        await _untilSaved();
      } finally {
        _releaseCaptureGuard();
      }
    } else {
      _armedAt = null;
      _setStatus(PerformanceCaptureStatus.armed);
    }
    return reason;
  }

  /// Disarms performance-recording capture — the **toggle-gesture** path
  /// (toolbar click, pedal Bank hold): a disarm within
  /// [disarmGuardWindow] of the matching [arm] is ignored, capture stays
  /// armed (D-GUARD; a fat-fingered re-press of the same physical control,
  /// not a deliberate disarm). Programmatic disarms that have nothing to do
  /// with that gesture — e.g. auto-disarm-before-load — must use
  /// [disarmAndFinalize] instead, which always proceeds.
  ///
  /// See [disarmAndFinalize] for what the disarm itself actually does;
  /// idempotent identically.
  Future<EngineResult> disarm() async {
    await _armFinished?.future;
    final dir = _armedDir;
    if (dir == null) return EngineResult.ok;
    final armedAt = _armedAt;
    if (armedAt != null && _now().difference(armedAt) < disarmGuardWindow) {
      return EngineResult.ok;
    }
    return await _finalizeArmed(dir);
  }

  /// Disarms performance-recording capture unconditionally — the
  /// **programmatic** path (the recorder ending a take that stopped on its
  /// own; a session change uses [disarmForSessionChange]): never subject to
  /// [disarm]'s double-press guard, which is built for a fat-fingered
  /// re-press of the arm/disarm control and must not silently skip a stop
  /// that has nothing to do with that gesture.
  ///
  /// Takes the disarm-time settled-lane snapshot pass (covers a track
  /// recorded fresh during the performance — recording finalization produces
  /// no retire event, so nothing else would persist its PCM), disarms the
  /// engine, and merges every snapshot into the sidecar with
  /// `finalized: true`.
  ///
  /// Idempotent — calling this while already disarmed is a no-op success.
  /// If `EnginePerformanceCapture.perfDisarm` itself fails (a stalled
  /// device), capture is left armed and finalize does not run — the rings
  /// and drain thread are retracted-but-running per its own contract, so
  /// finalizing now would race the still-writing drain thread.
  ///
  /// The engine's stop returns once the take's audio is complete. The loops it
  /// has still to write are waited for here, and the player goes on playing.
  ///
  /// The result is the engine's stop. When the take could not be finalized,
  /// [captureStatus] goes to idle, not done, and every file is kept for the
  /// next start's recovery or [finalizeStopped]; an error of the finalize
  /// itself is thrown too.
  ///
  /// Once the bundle is finalized, starts the offline render (dry stems,
  /// wet/FX-applied stems, and the reconstructed master bus — parts 7-8) in
  /// the background — this method returns as soon as the bundle itself is
  /// complete, without waiting on the render; poll [renderProgress] /
  /// [renderTrackStatuses] for its outcome.
  Future<EngineResult> disarmAndFinalize() async {
    await _armFinished?.future;
    final dir = _armedDir;
    if (dir == null) return EngineResult.ok;
    return await _finalizeArmed(dir);
  }

  /// [disarmAndFinalize] for a session that is about to replace the rig (an
  /// Open or a New session). The take is finalized the same way, and
  /// [endedBySessionChange] says so until the next take is finalized, so
  /// the recorder can say the recording was saved without opening its
  /// completion sheet over the new session (#1229, #1910).
  Future<EngineResult> disarmForSessionChange() async {
    await _armFinished?.future;
    final dir = _armedDir;
    if (dir == null) return EngineResult.ok;
    return await _finalizeArmed(dir, sessionChange: true);
  }

  /// Whether the take finalized last was ended by a session change
  /// ([disarmForSessionChange]) rather than by the player or by itself.
  bool get endedBySessionChange => _endedBySessionChange;
  bool _endedBySessionChange = false;

  /// The disarm-time snapshot of the take in [dir], taken while the engine
  /// is still the live session's.
  Future<PerformanceDisarmSnapshot> _disarmSnapshot(String dir) async {
    final (snapshot, written) = await _writeSettledLoops(dir, atDisarm: true);
    return PerformanceDisarmSnapshot(
      // Re-read here, not copied from the arm snapshot: D6's tempo lock
      // only engages once grid content exists, so a tempo dialed in — or
      // derived by the first loop — after an arm-over-empty-grid is only
      // knowable now. This is the authoritative tempo a DAW export stamps;
      // the arm-time copy serves a take cut before its Stop (#281); one cut
      // after it has this in its disarm snapshot file. Read before perfDisarm,
      // while the engine is still the live session's.
      tempoBpm: snapshot.tempoBpm,
      tracks: _describeLanes(snapshot, written),
      chains: _endChains(_chains()),
    );
  }

  /// [chains] as the end of a take records them. An empty one that says nothing
  /// else is left out.
  static List<PerformanceEndChain> _endChains(PerformanceChains chains) => [
    for (final chain in chains.laneChains)
      if (chain.effects.isNotEmpty || chain.input != null)
        PerformanceEndChain(
          channel: chain.channel,
          lane: chain.lane,
          input: chain.input,
          effects: chain.effects,
        ),
    for (final chain in chains.trackChains)
      if (chain.effects.isNotEmpty)
        PerformanceEndChain(channel: chain.channel, effects: chain.effects),
  ];

  /// The stop in flight. A second one that comes meanwhile (the drive pulled
  /// while the player stops the take) shares it: the engine stops once and
  /// one finalize writes the bundle.
  Future<EngineResult>? _stopping;

  /// [_disarmSnapshot], or null when the take's directory is gone: the drive
  /// was pulled. The loops then have nowhere to go, and the take must still
  /// stop; what reached the drive is finished when it comes back.
  Future<PerformanceDisarmSnapshot?> _disarmSnapshotUnlessGone(
    String dir,
  ) async {
    bool gone() => !Directory(dir).existsSync();
    if (gone()) return null;
    try {
      return await _disarmSnapshot(dir);
    } on FileSystemException {
      if (gone()) return null;
      rethrow;
    }
  }

  Future<EngineResult> _finalizeArmed(
    String dir, {
    bool sessionChange = false,
  }) => _stopping ??= _stopArmed(
    dir,
    sessionChange: sessionChange,
  ).whenComplete(() => _stopping = null);

  Future<EngineResult> _stopArmed(
    String dir, {
    required bool sessionChange,
  }) async {
    // Set before the status is published: the recorder reads it there.
    _endedBySessionChange = sessionChange;
    _setStatus(PerformanceCaptureStatus.finalizing);
    final PerformanceDisarmSnapshot? disarmSnapshot;
    final EngineResult result;
    try {
      disarmSnapshot = await _disarmSnapshotUnlessGone(dir);
      result = _engine.perfDisarm().toRepo;
    } on Object {
      // The lanes could not be exported, or the engine's disarm threw:
      // nothing has stopped and the take keeps its owner. Saying so keeps no
      // one waiting on a finalize that never started (#1639).
      _setStatus(PerformanceCaptureStatus.armed);
      rethrow;
    }
    if (!result.isOk) {
      _setStatus(PerformanceCaptureStatus.armed);
      return result;
    }
    // Nothing is capturing from here on, but the engine still writes the
    // take's loops, and closing the device waits for them with the sound off:
    // the guard stays until they are written, and the finalizing status
    // refuses the next arm. The finalize after that is file work that
    // _finalizesInFlight fences, and on Internal the guard goes before it. A
    // take on a USB drive keeps it through the finalize, which writes its WAVs
    // to that drive for as long as the take ran: a restart or an eject let in
    // meanwhile would cut them (#1177). Either way it is released in a
    // finally, so a finalize that throws leaves nothing refused behind it.
    _stopped = (dir: dir, arm: _armSnapshot, disarm: disarmSnapshot);
    final bool finalized;
    try {
      if (disarmSnapshot != null) {
        await _keepDisarmSnapshot(dir, disarmSnapshot);
      }
      await _untilSaved();
      if (_captureGuard?.operation.scope.generation == null) {
        _releaseCaptureGuard();
      }
      finalized = await _finalize(
        dir,
        armSnapshot: _armSnapshot,
        disarmSnapshot: disarmSnapshot,
        live: true,
      );
    } on Object {
      // The engine has stopped: the take is no longer live, whatever the
      // finalize did. It stays unfinalized on disk for the next start's
      // recovery or [finalizeStopped], and the repository is free to record
      // again.
      _armedDir = null;
      _armSnapshot = null;
      _armedAt = null;
      _setStatus(PerformanceCaptureStatus.idle);
      rethrow;
    } finally {
      _releaseCaptureGuard();
    }

    _armedDir = null;
    _armSnapshot = null;
    _armedAt = null;
    // Not done when nothing readable says what the take holds (SEG-289): it
    // waits, as after a finalize that threw.
    _setStatus(
      finalized ? PerformanceCaptureStatus.done : PerformanceCaptureStatus.idle,
    );
    return EngineResult.ok;
  }

  static const Duration _savedPollInterval = Duration(milliseconds: 20);

  /// Completes once the engine has written every file of the take it stopped.
  Future<void> _untilSaved() async {
    while (_engine.snapshot().isPerfSaving) {
      await Future<void>.delayed(_savedPollInterval);
    }
  }

  /// Writes [snapshot] into the take in [dir], with the length it belongs to.
  /// Without it only a cut before the finalize loses something.
  Future<void> _keepDisarmSnapshot(
    String dir,
    PerformanceDisarmSnapshot snapshot,
  ) async {
    final path = '$dir/$_disarmSnapshotFileName';
    try {
      await _replaceFile(
        path,
        '.pending',
        (pending) => pending.writeAsString(
          jsonEncode({
            'frames': readManifest(dir)?.native['capture_frames'],
            'snapshot': snapshot.toJson(),
          }),
          flush: true,
        ),
      );
      _syncRenamed(dir, path);
    } on FileSystemException catch (error) {
      _warn(dir, 'keeps no disarm snapshot while it is saved: $error');
    }
  }

  /// The snapshot [_keepDisarmSnapshot] left in [dir], or null without one. A
  /// take that is not [frames] long any more ends before that moment.
  PerformanceDisarmSnapshot? _keptDisarmSnapshot(String dir, int frames) {
    try {
      final json = jsonDecode(
        File('$dir/$_disarmSnapshotFileName').readAsStringSync(),
      ) as Map<String, dynamic>;
      if (json['frames'] != frames) return null;
      return PerformanceDisarmSnapshot.fromJson(
        json['snapshot'] as Map<String, dynamic>,
      );
    } on Object {
      return null;
    }
  }

  /// The take the engine stopped last and what it was finalized with, for
  /// [finalizeStopped].
  ({
    String dir,
    PerformanceArmSnapshot? arm,
    PerformanceDisarmSnapshot? disarm,
  })?
  _stopped;

  /// Finalizes the take in [dir] again, after a finalize that failed. One
  /// this run stopped is finalized as it was the first time: every frame on
  /// its drive counts, with the loops and the tempo of its end.
  /// [recoverCapture] would trust a USB drive's files only as far as the last
  /// checkpoint and cut the rest.
  ///
  /// [captureStatus] goes through finalizing to done, as after a stop, so the
  /// take is delivered; to idle when it is still not finalized.
  Future<void> finalizeStopped(String dir) async {
    final stopped = _stopped;
    if (stopped == null || stopped.dir != dir) return await recoverCapture(dir);
    _setStatus(PerformanceCaptureStatus.finalizing);
    var finalized = false;
    try {
      finalized = await _finalize(
        dir,
        armSnapshot: stopped.arm,
        disarmSnapshot: stopped.disarm,
        live: true,
      );
    } finally {
      _setStatus(
        finalized
            ? PerformanceCaptureStatus.done
            : PerformanceCaptureStatus.idle,
      );
    }
  }

  /// The takes a sync failed on. The system reports a failed write-back once
  /// and then drops the data, so a later sync that succeeds says nothing.
  final _writeFailed = <String>{};

  /// Completes once the finished take in [dir] is whole on its drive: its
  /// sidecar reads as finalized, every part it lists is there at its size,
  /// and the volume has written everything back. A restart or a shutdown asks
  /// this before it goes on, as a stop alone does not say so: a finalize that
  /// cannot tell what the take holds leaves it for the next start, and one
  /// whose last sync failed still ends (#1801). Throws
  /// [PerformanceTakeNotSaved] otherwise; once a sync of the take failed, every
  /// time.
  Future<void> confirmTake(String dir) async {
    final manifest = readManifest(dir);
    if (manifest == null || !manifest.finalized) {
      throw PerformanceTakeNotSaved(dir);
    }
    final parts = _partsOf(dir, manifest);
    // A take the drain wrote always holds its main output.
    final whole =
        (manifest.native['take_id'] == null || parts.any((p) => p.isMaster)) &&
        parts.every((part) {
          final file = File('$dir/${part.file}');
          return file.existsSync() && file.lengthSync() == part.bytes;
        });
    if (!whole) throw PerformanceTakeNotSaved(dir);
    final storageIo = _storageIo;
    if (_writeFailed.contains(dir)) {
      throw PerformanceTakeNotSaved(dir, writeFailed: true);
    }
    try {
      // Off the UI isolate: a slow stick takes seconds.
      await Isolate.run(() => storageIo().syncVolume(dir));
    } on Object catch (error) {
      _warn(dir, 'not confirmed on its drive: $error');
      _writeFailed.add(dir);
      throw PerformanceTakeNotSaved(dir, writeFailed: true);
    }
  }

  /// How long the finished take in [dir] is, as the Library lists it, when it
  /// stopped by itself; null when it was stopped, or is not finished.
  Duration? stoppedEarlyAt(String dir) =>
      readManifest(dir)?.stoppedEarly == null
      ? null
      : _readCapture(dir, recovered: false)?.duration;

  /// Scans the exports root for capture directories whose sidecar lacks
  /// `finalized: true` — evidence of a crash while armed (D-SALVAGE). An
  /// unreadable/corrupt sidecar counts as unfinalized too (the write itself
  /// was interrupted), and so does a take with a checkpoint slot but no
  /// sidecar at all (a power cut before the first sidecar was durable).
  Future<List<UnfinalizedCapture>> findUnfinalized() async {
    final root = Directory(await _exportsRoot());
    if (!root.existsSync()) return const [];
    final out = <UnfinalizedCapture>[];
    for (final entity in root.listSync()) {
      if (entity is! Directory) continue;
      // A hidden directory is a delete in progress, never a take.
      if (_basename(entity.path).startsWith('.')) continue;
      if (!File('${entity.path}/$manifestName').existsSync() &&
          !checkpointSlotNames.any(
            (slot) => File('${entity.path}/$slot').existsSync(),
          )) {
        continue;
      }
      if (!_sidecarFinalized(entity.path)) {
        out.add(
          UnfinalizedCapture(
            directory: entity.path,
            slug: _basename(entity.path),
          ),
        );
      }
    }
    return out;
  }

  /// Recovers a crashed (unfinalized) capture at [directory]: runs the same
  /// finalize path [disarm] does, minus a live disarm (there is no engine
  /// session left to stop) and minus a disarm-time snapshot pass (there is no
  /// live engine state left to snapshot). The arm-time snapshot recovers from
  /// its own crash-survival file when present. Also starts the offline
  /// render (dry stems, wet stems, master reconstruction), same as [disarm]
  /// — a salvage render is free (D-RENDER reads only from the capture
  /// directory, never the live engine).
  Future<void> recoverCapture(String directory) => _finalize(
    directory,
    armSnapshot: null,
    disarmSnapshot: null,
    live: false,
  );

  // ---- takes on a USB drive (SEG-58) --------------------------------------

  /// What Internal remembers of the take being recorded, when it goes to a
  /// USB drive; read only by a failed arm, which forgets it.
  DriveTake? _armedDriveTake;

  Future<String?> _driveTakesRoot() async {
    try {
      return await _exportsRoot();
    } on Exception catch (error) {
      _log?.call('performance: a USB take will not be remembered: $error');
      return null;
    }
  }

  /// Remembers the take about to be recorded to [dir] on [drive]. Null when
  /// Internal cannot hold the note (it is full): the take is recorded all the
  /// same, and only a pull would leave it unfinished.
  DriveTake? _rememberDriveTake(
    String exportsRoot,
    RecordingDrive drive,
    String takeId,
    String dir,
  ) {
    try {
      return DriveTake.create(
        exportsRoot,
        takeId: takeId,
        drive: drive,
        take: dir,
        io: _io,
      );
    } on Exception catch (error) {
      _warn(dir, 'cannot be recovered if its drive goes: $error');
      return null;
    }
  }

  Future<void> _forgetDriveTake(String takeId) async {
    try {
      final takes = Directory('${await _exportsRoot()}/${DriveTake.folder}');
      final note = Directory('${takes.path}/$takeId');
      if (note.existsSync()) note.deleteSync(recursive: true);
    } on Exception {
      return; // forgotten when its drive is next seen
    }
  }

  /// Whether a take is still to be finished on the drive [fingerprint].
  Future<bool> hasDriveTakes(String fingerprint) async =>
      DriveTake.on(await _exportsRoot(), fingerprint).isNotEmpty;

  /// Finishes, where they are, the takes that were being recorded to [drive]
  /// when it was pulled or the power was cut. [drive] must be mounted for
  /// writing, and the caller holds it for the call.
  ///
  /// A take is known by the drive's fingerprint and by the id in every part,
  /// and ends at the last checkpoint Internal holds. Audio past it is kept in
  /// the take's `after-checkpoint` folder. A take that is not there, or whose
  /// parts are not what was recorded, is left exactly as it is, and tried
  /// again when the drive next comes back. Nothing on the drive is deleted.
  ///
  /// Returns once the stems of each are rendered too, so the caller holds the
  /// drive until then; a render that was cut is done again. Internal forgets
  /// a take only when it is durable on its drive.
  ///
  /// Returns false when a take, a finalize or a render has the engine, or a
  /// render outlasted its wait: ask again later.
  Future<bool> recoverDriveTakes(RecordingDrive drive) async {
    for (final take in DriveTake.on(await _exportsRoot(), drive.fingerprint)) {
      if (_armedDir != null || _armInFlight || armBusy != null) return false;
      final dir = '${drive.mountPoint}/${take.path}';
      if (!Directory(dir).existsSync()) {
        _warn(dir, 'not recovered: it is not on its drive');
        continue;
      }
      // The app stopped during two recoveries of it (#1747): a third could
      // stop it at every start. Finished, it only goes without its stems.
      final stopped = _attemptsBegun(take.directory) >= 2;
      try {
        final finished = _finishedOnDrive(dir, take.takeId);
        if (stopped && !finished) {
          _warn(dir, 'not recovered: the app stopped during two recoveries');
          continue;
        }
        if (!stopped) _beginAttempt(take.directory);
        if (finished) {
          if (!stopped && !stemsRendered(dir)) _beginRender(dir);
        } else {
          await _finalize(
            dir,
            armSnapshot: null,
            disarmSnapshot: null,
            live: false,
            onDrive: take,
          );
        }
        if (!await _renderEnded()) return false;
        if (!stopped) _endAttempt(take.directory);
        // A drive that left meanwhile, or did not keep it, is tried again.
        if (_finishedOnDrive(dir, take.takeId) &&
            _syncRenamed(dir, '$dir/$manifestName')) {
          take.forget();
        }
      } on Object catch (error) {
        _warn(dir, 'not recovered, and left as it is: $error');
        if (!stopped) _endAttempt(take.directory);
      }
    }
    return true;
  }

  /// Waits for the render to end, as long as a boot recovery does; false when
  /// it did not.
  Future<bool> _renderEnded() async {
    var waited = Duration.zero;
    while (_rendersAsked) {
      if (_disposed || waited >= _bootRecoveryRenderTimeout) return false;
      await Future<void>.delayed(_bootRecoveryPollInterval);
      waited += _bootRecoveryPollInterval;
    }
    return true;
  }

  /// Whether [dir] holds the take [takeId], finalized.
  bool _finishedOnDrive(String dir, String takeId) {
    try {
      final json = jsonDecode(File('$dir/$manifestName').readAsStringSync());
      return json is Map<String, dynamic> &&
          json['finalized'] == true &&
          json['take_id'] == takeId;
    } on Exception {
      return false;
    }
  }

  /// Discards a crashed (unfinalized) capture at [directory] by deleting it
  /// outright — the counterpart to [recoverCapture] when the user chooses
  /// not to salvage it. A no-op if [directory] no longer exists, including
  /// when it goes away during the delete: a USB drive pulled under the take
  /// takes the directory with it, which is the end this asks for.
  ///
  /// A render still running on [directory] (a take too short to keep is
  /// discarded right after its finalize started one) is cancelled first, so
  /// the render slot is free and Capture is not refused for a take that no
  /// longer exists (#1638).
  Future<void> discardUnfinalized(String directory) =>
      _withFreeFiles(directory, () => _discardNow(directory));

  Future<void> _discardNow(String directory) async {
    _remadeSounds.removeOf(directory);
    if (_renderDir == directory && !renderProgress.done) {
      _cancelRender();
    }
    // Hidden first, as a delete is: a cut halfway through the delete must
    // not leave a checkpoint that the next start recovers as a take.
    final doomed =
        '${_dirname(directory)}/.${_basename(directory)}$deletingSuffix';
    try {
      if (Directory(doomed).existsSync()) {
        Directory(doomed).deleteSync(recursive: true);
      }
      Directory(directory).renameSync(doomed);
      Directory(doomed).deleteSync(recursive: true);
    } on FileSystemException {
      // Gone already, or going (a USB drive pulled under the take): remove
      // what is left; a hidden remainder is finished at the next start.
      for (final path in [directory, doomed]) {
        try {
          Directory(path).deleteSync(recursive: true);
        } on FileSystemException {
          continue;
        }
      }
    }
    _notifyCapturesChanged();
  }

  /// Boot-time crash salvage, run silently (D-SALVAGE, #679): salvages —
  /// finalize, stem render, move — every capture a crash
  /// left unfinalized, plus any bundle a previous boot finalized but never
  /// moved ([_strandedSalvage]), each finished bundle landing in
  /// `{exportsRoot}/`[recoveredDirName]`/<slug>/` — rendered, usable audio
  /// under the capture's own timestamped name. No prompt and no
  /// [captureStatus] emission: the only externally observable effects are
  /// the recovered bundles appearing on disk, and [arm]'s existing
  /// in-flight refusals (#671) holding for exactly as long as a salvage
  /// finalize or its render is running.
  ///
  /// Failure honesty: a salvage that could not finalize — a corrupt or
  /// missing sidecar, or a thrown write — leaves the raw bundle in place,
  /// untouched, to be retried at the next boot; what could not be rendered
  /// is never deleted. Retries are unbounded but cheap (the undecodable
  /// -sidecar case is [_finalize]'s documented early return). Nothing here
  /// deletes audio: a permanently unrecoverable bundle stays on disk for the
  /// user, and a recovered one stays in [recoveredDirName] until the user
  /// removes it. A failed *stem render* on a finalized bundle still moves it —
  /// the bundle is complete and valid without its stems, the same
  /// partial-success posture [_finalize] itself takes. Each capture is
  /// salvaged under its own guard: one bundle's failure never aborts its
  /// siblings, and nothing escapes to the caller (the composition root runs
  /// this unawaited — a throw here would be an unhandled zone error).
  ///
  /// Never runs against a live capture: if an [arm] landed in one of the
  /// await gaps before a salvage takes its finalize guard (the exports-root
  /// lookups here and inside [findUnfinalized] both suspend), the armed
  /// session owns both the drain thread and the engine's single render slot
  /// — salvaging then would finalize/rename the live directory out from
  /// under the drain, and the salvage render would steal [renderProgress]
  /// from the take's own later disarm. Armed state is re-checked before
  /// every capture and again before each move; whatever is skipped waits
  /// for the next boot.
  ///
  /// It also removes the remade sounds of the last start ([remadeSound]).
  Future<void> runBootRecovery() {
    _remadeSounds.start();
    return _sweep(const {});
  }

  /// [runBootRecovery], salvaging the bundles in [retry] even though they
  /// are marked failed ([retryUnrecovered]).
  Future<void> _sweep(Set<String> retry) async {
    final previous = _unrecovered.toSet();
    _unrecovered.clear();
    final String root;
    try {
      root = await _exportsRoot();
    } on Object catch (error) {
      // Cannot resolve the root: nothing to recover this boot.
      _log?.call('performance: recovery found no exports root: $error');
      return;
    }
    _finishDeletes(root);
    await _reattachArmSnapshots(root);
    final List<UnfinalizedCapture> unfinalized;
    try {
      unfinalized = await findUnfinalized();
    } on Object catch (error) {
      _log?.call('performance: recovery cannot list the takes: $error');
      return;
    }
    // Stranded bundles first (already finalized — the cheapest to finish),
    // then the crashed captures. Both go through the same per-capture
    // salvage, so a stranded bundle gets its stem render RE-attempted (the
    // render never survives the reboot that stranded it) rather than being
    // moved stemless.
    final pending = [
      ..._strandedSalvage(root),
      for (final capture in unfinalized) capture.directory,
    ];
    for (var i = 0; i < pending.length; i++) {
      final dir = pending[i];
      // Between-captures re-check, not just per-directory: a live arm owns
      // the one global render slot, so salvaging ANY capture while armed
      // would corrupt the take's own render/disarm flow, not only its
      // directory. Deferring the remainder to the next boot is the honest
      // outcome — recovery is a background nicety, the live take is not.
      //
      // A render still in flight — a prior capture's salvage timed out on
      // it — squats the engine's one global render slot: the next salvage's
      // renderBegin would be refused, its wait would watch the WRONG
      // render, and the bundle would land in the recovered area stemless
      // with its marker gone. Stop; the remainder waits for the next boot.
      // A later try for another take gives way instead.
      if (_armedDir != null || _armInFlight || _rendersAsked) {
        final why = [
          if (_armedDir != null || _armInFlight) 'a take is armed',
          if (_rendersAsked) 'a render is running',
        ].join(' and ');
        _log?.call(
          'performance: recovery leaves ${pending.length - i} take(s) for '
          'the next start: $why',
        );
        // What this sweep does not reach and was not recovered (counted
        // before, or marked failed) still is not.
        _unrecovered.addAll(
          pending
              .skip(i)
              .where(
                (d) =>
                    previous.contains(d) ||
                    File('$d/$recoveryFailedName').existsSync() ||
                    _attemptsBegun(d) >= 2,
              ),
        );
        return;
      }
      if (retry.contains(dir)) {
        _clearFailed(dir);
      } else if (_salvageFailed(dir)) {
        // A salvage the app did not survive is not run again by itself:
        // the take is counted as not recovered until the player asks again.
        _unrecovered.add(dir);
        continue;
      }
      await _recoverSilently(root, dir);
      // Still in place and still unfinalized: this boot could not recover
      // it. Its files stay; the player is told.
      if (Directory(dir).existsSync() && !_sidecarFinalized(dir)) {
        _unrecovered.add(dir);
      }
    }
  }

  /// Puts back the arm snapshot of every finished take in [root] or its
  /// recovered area that a build with #1844 finalized without it: its
  /// manifest has no `armSnapshot`, and its `arm-snapshot.json`, kept in
  /// the bundle, was written before capture destinations (#1853). The
  /// snapshot reads with the take's channel layout, as a recovery does, and
  /// the file is removed once the manifest holds it. A take whose files do
  /// not read stays as it is, logged.
  Future<void> _reattachArmSnapshots(String root) async {
    for (final parent in [root, '$root/$recoveredDirName']) {
      final List<FileSystemEntity> entries;
      try {
        entries = Directory(parent).listSync();
      } on FileSystemException {
        continue;
      }
      for (final entity in entries) {
        final dir = entity.path;
        final armFile = File('$dir/$_armSnapshotFileName');
        // A hidden directory is a delete in progress, never a take; an
        // unfinalized one is the salvage's.
        if (entity is! Directory ||
            _basename(dir).startsWith('.') ||
            dir == _armedDir ||
            !armFile.existsSync() ||
            !_sidecarFinalized(dir)) {
          continue;
        }
        try {
          final json = jsonDecode(
            File('$dir/$manifestName').readAsStringSync(),
          ) as Map<String, dynamic>;
          if (json.containsKey('armSnapshot')) continue;
          final arm =
              jsonDecode(armFile.readAsStringSync()) as Map<String, dynamic>;
          if (!PerformanceArmSnapshot.writtenBeforeDestinations(arm)) {
            continue;
          }
          // Read first, so one that does not read stays in its file. Only
          // the one key is added, as it was written; the rest of the
          // manifest is written back as it was read.
          PerformanceArmSnapshot.fromJson(
            arm,
            channelLayout: json['channel_layout'],
          );
          json['armSnapshot'] = arm;
          await _publishManifest(dir, json);
        } on Object catch (error) {
          _warn(dir, 'keeps $_armSnapshotFileName unread: $error');
          continue;
        }
        _warn(dir, 'has its arm snapshot back from $_armSnapshotFileName');
        try {
          armFile.deleteSync();
        } on FileSystemException {
          // Read and kept in the manifest: a leftover file is never read
          // again, since the manifest now has its snapshot.
        }
      }
    }
  }

  /// Whether [runBootRecovery] would have real salvage work this boot:
  /// captures a crash left unfinalized OR stranded finalized bundles still
  /// awaiting their move ([_strandedSalvage]). The app's boot probe reads
  /// this — not [findUnfinalized] alone — because a stranded-only boot
  /// re-attempts a stem render that holds [arm]'s gates just as long as a
  /// fresh salvage does, and a probe blind to it would leave the record
  /// button enabled-looking while every press is silently refused
  /// (#679 r4). `false` when the exports root cannot even be resolved,
  /// mirroring [runBootRecovery]'s own no-op on that boot.
  Future<bool> hasBootRecoveryWork() async {
    final String root;
    try {
      root = await _exportsRoot();
    } on Exception {
      return false;
    }
    if (_strandedSalvage(root).any((dir) => !_salvageFailed(dir))) {
      return true;
    }
    return (await findUnfinalized()).any(
      (capture) => !_salvageFailed(capture.directory),
    );
  }

  /// Salvages again every take [unrecoveredTakes] names, as a start does
  /// but past their failed mark (#1747): the player's Try again on the
  /// notice that says a take could not be recovered. Each gets one more
  /// salvage: one the app does not survive marks it failed again at the next
  /// start. A take the sweep does not reach (a take is being recorded, a
  /// render is still running) keeps its mark and stays counted.
  Future<void> retryUnrecovered() => _sweep(_unrecovered.toSet());

  /// Lifts [dir]'s failed mark for one more salvage: it is recorded as one
  /// salvage already interrupted, so the next that is fails it again.
  void _clearFailed(String dir) {
    try {
      File('$dir/$recoveryAttemptName').writeAsStringSync('1\n');
      final mark = File('$dir/$recoveryFailedName');
      if (mark.existsSync()) mark.deleteSync();
    } on FileSystemException {
      return; // the salvage below runs; its own write reports a bad disk
    }
  }

  /// Whether [dir]'s salvage is marked failed, marking it now when the app
  /// stopped during two salvages of it in a row ([recoveryAttemptName]). One
  /// interrupted salvage is run again: a restart or a power cut also stops
  /// one, and the boot id cannot tell those from a kill (an app restarted
  /// by its service runs in the same boot).
  bool _salvageFailed(String dir) {
    if (File('$dir/$recoveryFailedName').existsSync()) return true;
    if (_attemptsBegun(dir) < 2) return false;
    // Said once, when it is marked: the mark stays on disk, and the take is
    // reported at every start until the player tries again.
    _warn(
      dir,
      'not recovered: the app stopped during its last two salvages; it is '
      'marked failed and waits for Try again',
    );
    try {
      File('$dir/$recoveryFailedName').writeAsStringSync('');
      File('$dir/$recoveryAttemptName').deleteSync();
    } on FileSystemException {
      // Unwritable: still not run this boot; the next start decides again.
    }
    return true;
  }

  /// How many salvages of [dir] began without ending (0 when none).
  int _attemptsBegun(String dir) {
    final file = File('$dir/$recoveryAttemptName');
    try {
      if (!file.existsSync()) return 0;
      return int.tryParse(file.readAsStringSync().trim()) ?? 1;
    } on FileSystemException {
      return 1;
    }
  }

  /// One capture's silent salvage: finalize + render in place, then — only
  /// once the sidecar proves finalized — move the bundle into the recovered
  /// area. The fire-and-forget stem render works on [dir]'s path on its own
  /// worker thread, so the move waits (bounded) for [renderProgress] to
  /// report done rather than renaming the directory out from under in-flight
  /// writes. The whole body is guarded: any failure keeps the bundle for the
  /// next boot's retry and lets the caller's loop continue to the next
  /// capture rather than escaping as an unhandled error.
  Future<void> _recoverSilently(String root, String dir) async {
    try {
      // Belt to the caller's armed bail: never, under any interleaving,
      // touch the directory the drain thread is writing.
      if (dir == _armedDir) {
        _warn(dir, 'not recovered: it is the take being recorded');
        return;
      }
      // Dropped before the finalize, removed only after the move lands (in
      // [_moveToRecovered]): a crash or render timeout between those two
      // points strands a finalized bundle in the exports root, where it is
      // indistinguishable from a normal finished take by its sidecar alone —
      // the marker is what lets the next boot's [_strandedSalvage] finish
      // the move instead of the bundle falling outside retention forever.
      File('$dir/$recoveryMarkerName').writeAsStringSync('');
      // Begun: if the app stops before it ends, the next start knows
      // (#1747). Written before the finalize, which can be as heavy as the
      // render for a take from before #1198.
      _beginAttempt(dir);
      if (_sidecarFinalized(dir)) {
        // A stranded bundle: its finalize already completed on a previous
        // boot, and re-running it would do real damage, not just waste work
        // — [_finalize] resolves the arm snapshot only from the
        // crash-survival file (deleted by that first finalize) and reads
        // only the native fields back, so a second pass would rewrite the
        // manifest with its armSnapshot (the chains/routing the export
        // depends on) stripped. Only the stem render is re-attempted — a
        // render never survives the reboot that stranded the bundle. Its
        // result is deliberately unchecked, [_finalize]'s own
        // partial-success posture: the bundle is complete without stems.
        _beginRender(dir);
      } else {
        await recoverCapture(dir);
      }
      var waited = Duration.zero;
      while (_rendersAsked) {
        if (waited >= _bootRecoveryRenderTimeout) {
          _warn(
            dir,
            'not moved: its stem render outlasted '
            '${_bootRecoveryRenderTimeout.inSeconds} s; the next start '
            'finishes it',
          );
          // A wedged render must not park recovery forever. Keep the bundle
          // where it is — marker intact — so the next boot re-salvages it,
          // stem render and all; the caller's loop then stops on the very
          // render this wait gave up on (see the render-slot check there).
          // The attempt stays while the render still runs (an app that
          // stops during it has not survived this salvage), and ends with
          // it.
          unawaited(_endAttemptWhenRendered(dir));
          return;
        }
        await Future<void>.delayed(_bootRecoveryPollInterval);
        waited += _bootRecoveryPollInterval;
      }
      // Ended, however it went: the app survived this salvage.
      _endAttempt(dir);
      // Nothing recovered; retried later. The finalize said why.
      if (!_sidecarFinalized(dir)) return;
      // Re-checked at the last synchronous moment before the rename: the
      // awaits above suspended this salvage, and the one directory that must
      // never be renamed is the live capture's.
      if (_armedDir != null || _armInFlight) {
        _warn(dir, 'not moved: a take was armed; the next start moves it');
        return;
      }
      _moveToRecovered(root, dir);
    } on Object catch (error) {
      // One capture's failure neither aborts the loop for its siblings nor
      // escapes the unawaited boot call as an unhandled zone error: an
      // [Error] from a sidecar that decodes to the wrong shape included.
      // The bundle (and its marker) stay for the next boot; a failure the
      // app survived is no reason not to try again then.
      _warn(dir, 'not recovered: $error');
      if (!_rendersAsked) _endAttempt(dir);
      return;
    }
  }

  /// Ends [dir]'s attempt once the render a timed-out salvage left running
  /// is done, or another render has taken the slot (so it is done too).
  Future<void> _endAttemptWhenRendered(String dir) async {
    while (!_disposed && _renderDir == dir && !renderProgress.done) {
      await Future<void>.delayed(_bootRecoveryPollInterval);
    }
    if (!_disposed) _endAttempt(dir);
  }

  /// Counts one more salvage begun in [dir]'s [recoveryAttemptName].
  void _beginAttempt(String dir) =>
      File('$dir/$recoveryAttemptName')
          .writeAsStringSync('${_attemptsBegun(dir) + 1}\n', flush: true);

  /// Removes [dir]'s [recoveryAttemptName]: its salvage has ended.
  void _endAttempt(String dir) {
    try {
      final file = File('$dir/$recoveryAttemptName');
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      return; // read as an interrupted salvage at the next start
    }
  }

  /// Moves a finalized salvage bundle at [dir] under [recoveredDirName]
  /// (collision-suffixed, never overwriting a prior recovery) and removes
  /// its [recoveryMarkerName] — the marker's removal is what declares the
  /// salvage complete.
  ///
  /// Writes the [recoveredAtStampName] stamp on the SOURCE, before anything
  /// else in the move: the rename then carries it atomically, so no crash
  /// window can land a bundle in the recovered area unstamped. A failure
  /// anywhere mid-move merely leaves a stamp travelling with the bundle,
  /// which the next boot's retry overwrites with its own fresh landing
  /// time.
  void _moveToRecovered(String root, String dir) {
    File('$dir/$recoveredAtStampName')
        .writeAsStringSync(_now().millisecondsSinceEpoch.toString());
    final recoveredRoot = '$root/$recoveredDirName';
    Directory(recoveredRoot).createSync(recursive: true);
    final slug = _basename(dir);
    var target = '$recoveredRoot/$slug';
    var suffix = 1;
    while (Directory(target).existsSync()) {
      target = '$recoveredRoot/$slug-$suffix';
      suffix++;
    }
    Directory(dir).renameSync(target);
    _owedMoved(dir, target);
    _syncRenamedDirectory(target);
    _syncRenamedDirectory(recoveredRoot);
    final marker = File('$target/$recoveryMarkerName');
    if (marker.existsSync()) marker.deleteSync();
    _notifyCapturesChanged();
  }

  /// Bundles a previous boot finalized but never moved: still carrying
  /// [recoveryMarkerName] AND finalized means salvage output stranded
  /// between its finalize and its rename (a crash in that window, or a
  /// render timeout). [runBootRecovery] routes these through the same
  /// per-capture salvage as crashed captures, so their stem render — which
  /// never survives the reboot that stranded them — is re-attempted before
  /// the move. A marked bundle still *unfinalized* is left for the normal
  /// [findUnfinalized] path, and unmarked finalized bundles are the user's
  /// own finished takes, never touched. An unreadable root yields nothing —
  /// this boot skips the sweep rather than crashing it.
  List<String> _strandedSalvage(String root) {
    final out = <String>[];
    final List<FileSystemEntity> entries;
    try {
      entries = Directory(root).listSync();
    } on FileSystemException {
      return out; // missing or unreadable root: nothing stranded to see
    }
    for (final entity in entries) {
      if (entity is! Directory) continue;
      if (entity.path == _armedDir) continue; // never the live capture
      if (!File('${entity.path}/$recoveryMarkerName').existsSync()) continue;
      if (!_sidecarFinalized(entity.path)) continue;
      out.add(entity.path);
    }
    return out;
  }

  /// Whether [dir]'s sidecar provably reads back with `finalized: true` — a
  /// checked read: absent, unreadable, undecodable, or wrong-shaped all
  /// answer `false` rather than throwing (a sidecar written by a crashing
  /// process can be malformed in ways that raise [Error]s from the decode
  /// casts, not just [FormatException]). Shared by [findUnfinalized] and
  /// Whether the take in [dir] logged any event: its `events.log` reads and
  /// holds at least one entry. A missing or unreadable log has none.
  bool captureHasEvents(String dir) {
    final entries = EventLogReader.readAll(dir);
    return entries != null && entries.isNotEmpty;
  }

  /// The sidecar ([manifestName]) of the take in [dir], or `null` when it is
  /// missing, unreadable, or well-formed JSON of the wrong shape. The durable
  /// record of what the drain thread actually wrote: unlike the engine's live
  /// counters, it survives a reconfigure.
  PerformanceManifest? readManifest(String dir) {
    try {
      final manifestFile = File('$dir/$manifestName');
      if (!manifestFile.existsSync()) return null;
      return PerformanceManifest.fromJson(
        jsonDecode(manifestFile.readAsStringSync()) as Map<String, dynamic>,
      );
    } on Object {
      return null;
    }
  }

  /// [runBootRecovery]'s move-only-what-recovered check.
  bool _sidecarFinalized(String dir) {
    try {
      final manifestFile = File('$dir/$manifestName');
      if (!manifestFile.existsSync()) return false;
      final json =
          jsonDecode(manifestFile.readAsStringSync()) as Map<String, dynamic>;
      return json['finalized'] == true;
    } on Object {
      return false;
    }
  }

  /// Renames the finished recording [capture] (the Library's Rename) and
  /// returns it under its new name: [to] folded into a folder-safe slug.
  ///
  /// The name is the take's directory, so one rename moves its audio, stems,
  /// logs and DAW project together, or nothing. The sidecar's slug, which
  /// says when it was recorded, stays.
  ///
  /// Throws [ArgumentError] when [to] folds to nothing usable, and
  /// [PerformanceNameCollision] when a take in the exports root or its
  /// recovered area has the name; captures are never overwritten. Refused
  /// like [deleteCapture] otherwise. Renaming to the same slug changes
  /// nothing.
  Future<CaptureSummary> renameCapture(
    CaptureSummary capture,
    String to,
  ) async {
    final slug = performanceCaptureSlug(to);
    if (slug == null) {
      throw ArgumentError.value(to, 'to', 'not a valid capture name');
    }
    return await _withFreeFiles(capture.path, () => _renameNow(capture, slug));
  }

  Future<CaptureSummary> _renameNow(CaptureSummary capture, String slug) async {
    final root = await _exportsRoot();
    final dir = capture.path;
    _checkFinishedAndIdle(root, dir);
    if (slug == _basename(dir)) return capture;
    for (final parent in [root, '$root/$recoveredDirName']) {
      final taken = '$parent/$slug';
      // Where the volume ignores case, a change of case finds the take itself.
      if (FileSystemEntity.typeSync(taken) != FileSystemEntityType.notFound &&
          !FileSystemEntity.identicalSync(taken, dir)) {
        throw PerformanceNameCollision(slug: slug);
      }
    }
    final guard = _guards.enter(
      GuardKind.sessionWrite,
      GuardScope.internal(item: dir),
      purpose: renamePurpose,
    );
    final target = '${_dirname(dir)}/$slug';
    try {
      Directory(dir).renameSync(target);
      _remadeSounds.moved(dir, target);
      _owedMoved(dir, target);
      _syncRenamedDirectory(target);
    } finally {
      guard.release();
    }
    _notifyCapturesChanged();
    return capture.movedTo(target, name: slug);
  }

  /// Throws [ArgumentError] unless [dir] is a finished take in the exports
  /// [root] or its recovered area, and [PerformanceCaptureBusy] while a take
  /// is being recorded, finalized or rendered: any of them may be writing
  /// into a bundle.
  void _checkFinishedAndIdle(String root, String dir) {
    final parent = _dirname(dir);
    if ((parent != root && parent != '$root/$recoveredDirName') ||
        _basename(dir) == recoveredDirName ||
        !_sidecarFinalized(dir)) {
      throw ArgumentError.value(dir, 'capture', 'not a finished take');
    }
    if (_armedDir != null ||
        _armInFlight ||
        _finalizesInFlight > 0 ||
        _armHolds > 0 ||
        !renderProgress.done) {
      throw const PerformanceCaptureBusy();
    }
  }

  String _dirname(String path) {
    final idx = path.lastIndexOf(RegExp(r'[/\\]'));
    return idx == -1 ? '.' : path.substring(0, idx);
  }

  /// The DAW project files a bundle carries once written: the Ableton Live
  /// Set and the plain-text effect chains it is read with.
  static const List<String> dawProjectFiles = ['project.als', 'fx-chains.txt'];

  /// Every finished recording, newest first (#1178 Part 7): the takes in the
  /// exports root and the ones boot recovery salvaged under
  /// [recoveredDirName], which are kept and listed with
  /// [CaptureSummary.recovered] set (owner decision: no automatic delete
  /// from the Library's point of view).
  ///
  /// Left out: the take being recorded, any bundle whose sidecar is not
  /// finalized (a crash the boot salvage has not finished), and any bundle
  /// still carrying [recoveryMarkerName] (salvage output that has not moved
  /// yet). An unreadable sidecar leaves its bundle out; a missing root lists
  /// nothing, and one that does not read throws [FileSystemException]. A
  /// recovered folder that does not read leaves only its own takes out.
  Future<List<CaptureSummary>> listCaptures() async {
    final root = await _exportsRoot();
    final out = <CaptureSummary>[..._capturesIn(root, recovered: false)];
    try {
      out.addAll(_capturesIn('$root/$recoveredDirName', recovered: true));
    } on FileSystemException {
      // The takes in the root still list.
    }
    final epoch = DateTime.fromMillisecondsSinceEpoch(0);
    out.sort((a, b) {
      final byTime = (b.startedAt ?? epoch).compareTo(a.startedAt ?? epoch);
      return byTime != 0 ? byTime : a.name.compareTo(b.name);
    });
    return out;
  }

  List<CaptureSummary> _capturesIn(String dir, {required bool recovered}) {
    final listed = Directory(dir);
    if (!listed.existsSync()) return const [];
    return [
      for (final entity in listed.listSync())
        // The take being recorded is never finalized, so it is left out
        // with the crashed ones.
        if (entity is Directory &&
            !_basename(entity.path).startsWith('.') &&
            (recovered || _basename(entity.path) != recoveredDirName) &&
            !File('${entity.path}/$recoveryMarkerName').existsSync())
          ?_readCapture(entity.path, recovered: recovered),
    ];
  }

  CaptureSummary? _readCapture(String dir, {required bool recovered}) {
    final manifest = readManifest(dir);
    if (manifest == null || !manifest.finalized) return null;
    final parts = _partsOf(dir, manifest);
    final listed = [
      for (final part in parts)
        if (part.isMaster) part.frames,
    ];
    final files = _companionFiles(dir, parts);
    return CaptureSummary(
      path: dir,
      name: _basename(dir),
      startedAt: performanceSlugTime(manifest.slug),
      durationFrames: listed.isEmpty
          ? manifest.captureFrames
          : listed.reduce((a, b) => a + b),
      sampleRate: manifest.sampleRate,
      recovered: recovered,
      hasDawProject: File('$dir/${dawProjectFiles.first}').existsSync(),
      takeId: _takeIdOf(dir, manifest),
      stemsReady: files.any((file) => file.name == _stemIndex),
      bytes: files.fold(0, (sum, file) => sum + file.bytes),
      parts: parts,
    );
  }

  /// The folder of a take that holds its listening copy (SEG-350): a file for
  /// each part of the main output, under the same name. The engine writes it
  /// beside the take and gives it this name when every file is complete.
  static const String listeningDirName = 'listening';

  /// What is heard, exported and shared as [capture], in order: its listening
  /// copy, each file under [listeningDirName] with the frames of the part it is
  /// of, or the [CaptureSummary.masterParts] of a take without one.
  ///
  /// Read from the disk each time: a copy is made while the take is listed.
  List<CapturePart> listeningParts(CaptureSummary capture) {
    final copy = _listeningCopyOf(capture.path, capture.parts);
    return copy.isEmpty ? capture.masterParts : copy;
  }

  /// The listening copy of the take in [dir], or nothing when it has none or
  /// a file of it is missing.
  List<CapturePart> _listeningCopyOf(String dir, List<CapturePart> parts) {
    if (!_isDirectory('$dir/$listeningDirName')) return const [];
    final copy = <CapturePart>[];
    for (final part in parts) {
      if (!part.isMaster) continue;
      final file = '$listeningDirName/${part.file}';
      final bytes = _fileBytes('$dir/$file');
      if (bytes == null) return const [];
      copy.add(
        CapturePart(
          stream: part.stream,
          index: part.index,
          file: file,
          frames: part.frames,
          bytes: bytes,
        ),
      );
    }
    return copy;
  }

  /// The take's id: the sidecar's, or for a take from before ids one made
  /// from the slug it was armed under. That slug was its folder's name, and a
  /// rename changes only the folder.
  String _takeIdOf(String dir, PerformanceManifest manifest) {
    final id = manifest.native['take_id'];
    if (id is String && _takeIdHex.hasMatch(id)) return id;
    final slug = manifest.slug.isEmpty ? _basename(dir) : manifest.slug;
    return _io.digestBytes(utf8.encode(slug)).substring(0, 32);
  }

  /// The take's audio parts in order: the sidecar's `parts` list (#1198's
  /// format) when it has one, or the single-file `master.wav` and
  /// `live-input-<n>.wav` of a take written before it. A `parts` list that
  /// does not read is read as no parts: the take is listed without audio
  /// rather than with a guess at it.
  List<CapturePart> _partsOf(String dir, PerformanceManifest manifest) {
    final listed = manifest.native['parts'];
    if (listed is List<dynamic>) {
      try {
        final parts =
            [
              for (final entry in listed)
                CapturePart.fromJson(entry as Map<String, dynamic>),
            ]..sort(
              (a, b) => a.stream != b.stream
                  ? a.stream.compareTo(b.stream)
                  : a.index.compareTo(b.index),
            );
        return parts;
      } on Object {
        return const [];
      }
    }
    final layout =
        manifest.native['channel_layout'] as Map<String, dynamic>? ?? const {};
    final inputs = [
      for (final c in (layout['captured_inputs'] as List<dynamic>? ?? const []))
        if (c is num) c.toInt(),
    ]..sort();
    return [
      ?_legacyPart(dir, 'master.wav', 0, manifest.captureFrames),
      for (final input in inputs)
        ?_legacyPart(
          dir,
          'live-input-$input.wav',
          1 + input,
          manifest.captureFrames,
        ),
    ];
  }

  CapturePart? _legacyPart(String dir, String file, int stream, int frames) {
    final f = File('$dir/$file');
    if (!f.existsSync()) return null;
    return CapturePart(
      stream: stream,
      index: 1,
      file: file,
      frames: frames,
      bytes: f.lengthSync(),
    );
  }

  /// The files of [capture]'s DAW package, relative to its directory, that
  /// exist on disk: every audio part in order, the rendered stems and lane
  /// loops the Live Set points at (`stems/dry/`, `stems/wet/`, `loops/`),
  /// then the [dawProjectFiles]. The Library copies them keeping these
  /// paths, so the Live Set opens on the drive with none of its media
  /// missing (#1799).
  List<String> dawPackageFiles(CaptureSummary capture) {
    final dir = capture.path;
    final stems = <String>[];
    for (final folder in const ['stems/dry', 'stems/wet', 'loops']) {
      final List<FileSystemEntity> entries;
      try {
        entries = Directory('$dir/$folder').listSync();
      } on FileSystemException {
        continue;
      }
      stems.addAll(
        [
          for (final e in entries)
            if (e is File && e.path.toLowerCase().endsWith('.wav'))
              '$folder/${_basename(e.path)}',
        ]..sort(),
      );
    }
    return [
      for (final part in capture.parts)
        if (File('$dir/${part.file}').existsSync()) part.file,
      ...stems,
      for (final file in dawProjectFiles)
        if (File('$dir/$file').existsSync()) file,
    ];
  }

  /// The files of [capture] a phone or tablet may read, each under the
  /// `name` it is known by there and the `path` it is at, both relative to the
  /// take's directory: the sidecar, the event log, the main output and each
  /// input as it was heard, and once they are all rendered the stems with
  /// their index. Everything else in a take is the console's own. The app runs
  /// as root, so a link is never listed.
  ///
  /// The two differ for the main output of a take with a listening copy
  /// ([listeningParts]): that is what the phone plays and shares, under the
  /// name of the part it is of.
  List<({String name, String path})> companionFiles(CaptureSummary capture) {
    final files = _companionFiles(capture.path, capture.parts);
    return [for (final file in files) (name: file.name, path: file.path)];
  }

  List<({String name, String path, int bytes})> _companionFiles(
    String dir,
    List<CapturePart> parts,
  ) {
    final copies = {
      for (final copy in _listeningCopyOf(dir, parts)) copy.index: copy.file,
    };
    final files = [
      for (final name in const [manifestName, 'events.log'])
        (name: name, path: name),
      for (final part in parts)
        if (part.stream < PerfTarget.rawStreamBase)
          (
            name: part.file,
            path: (part.isMaster ? copies[part.index] : null) ?? part.file,
          ),
      if (_hasEveryStem(dir)) ...[
        (name: _stemIndex, path: _stemIndex),
        for (final folder in const ['stems/wet', 'stems/heard', 'stems/dry'])
          for (final name in _wavsIn(dir, folder)) (name: name, path: name),
      ],
    ];
    return [
      for (final (:name, :path) in files)
        if (_fileBytes('$dir/$path') case final bytes?)
          (name: name, path: path, bytes: bytes),
    ];
  }

  static const String _stemIndex = 'stems/stems.json';

  /// Whether the take in [dir] has every stem. A render that lost some still
  /// writes its index, with what there is.
  bool _hasEveryStem(String dir) =>
      _isDirectory('$dir/stems') &&
      _fileBytes('$dir/$_stemIndex') != null &&
      _stemsIn(dir) == _Stems.all;

  /// What the render's index in [dir] says of the take's stems.
  _Stems _stemsIn(String dir) {
    try {
      return switch (jsonDecode(File('$dir/$_stemIndex').readAsStringSync())) {
        {'partial': true, 'final': true} => _Stems.allThereCanBe,
        {'partial': true} => _Stems.some,
        _ => _Stems.all,
      };
    } on FormatException {
      return _Stems.all;
    } on FileSystemException {
      return _Stems.none;
    }
  }

  List<String> _wavsIn(String dir, String folder) {
    if (!_isDirectory('$dir/$folder')) return const [];
    try {
      return [
        for (final e in Directory('$dir/$folder').listSync(followLinks: false))
          if (e.path.endsWith('.wav')) '$folder/${_basename(e.path)}',
      ]..sort();
    } on FileSystemException {
      return const [];
    }
  }

  static bool _isDirectory(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false) ==
      FileSystemEntityType.directory;

  /// The size of the regular file at [path]; null for anything else.
  static int? _fileBytes(String path) {
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    final stat = FileStat.statSync(path);
    return stat.type == FileSystemEntityType.file ? stat.size : null;
  }

  /// Deletes the finished recording [capture] from internal storage (the
  /// Library's confirmed Delete, #1178 Part 7).
  ///
  /// Refused with [PerformanceCaptureBusy] while a take is being recorded,
  /// finalized or rendered, since any of them may be writing into a bundle,
  /// and with [GuardRefused] when the guard table forbids a bundle write
  /// (a shutdown in flight). Refuses a path that is not a finished take
  /// in the exports root or its recovered area with [ArgumentError].
  Future<void> deleteCapture(CaptureSummary capture) =>
      _withFreeFiles(capture.path, () => _deleteNow(capture));

  /// Runs [change] on the take in [dir] once no listening copy is written
  /// into it and no remade sound is read from it.
  Future<T> _withFreeFiles<T>(String dir, Future<T> Function() change) async {
    await Future.wait([_listeningCopies.hold(dir), _remadeSounds.hold(dir)]);
    try {
      return await change();
    } finally {
      _listeningCopies.release();
      _remadeSounds.release();
    }
  }

  Future<void> _deleteNow(CaptureSummary capture) async {
    final root = await _exportsRoot();
    final dir = capture.path;
    _checkFinishedAndIdle(root, dir);
    final guard = _guards.enter(
      GuardKind.sessionWrite,
      GuardScope.internal(item: dir),
      purpose: deletePurpose,
    );
    try {
      // One rename takes the whole take out of the listing at once (atomic
      // on the internal ext4); the recursive delete then works on a hidden
      // directory, and the next boot finishes one a cut left behind.
      final doomed = '${_dirname(dir)}/.${_basename(dir)}$deletingSuffix';
      if (Directory(doomed).existsSync()) {
        Directory(doomed).deleteSync(recursive: true);
      }
      Directory(dir).renameSync(doomed);
      _remadeSounds.removeOf(dir);
      debugBeforeDeleting?.call(doomed);
      try {
        Directory(doomed).deleteSync(recursive: true);
      } on FileSystemException {
        // Hidden already; the next boot removes the rest.
      }
    } finally {
      guard.release();
    }
    _notifyCapturesChanged();
  }

  /// Removes the takes a delete hid but could not finish ([deletingSuffix]),
  /// in the exports root and the recovered area.
  void _finishDeletes(String root) {
    for (final dir in [root, '$root/$recoveredDirName']) {
      final List<FileSystemEntity> entries;
      try {
        entries = Directory(dir).listSync();
      } on FileSystemException {
        continue;
      }
      for (final e in entries) {
        final name = _basename(e.path);
        if (e is Directory &&
            name.startsWith('.') &&
            name.endsWith(deletingSuffix)) {
          try {
            e.deleteSync(recursive: true);
          } on FileSystemException {
            continue;
          }
        }
      }
    }
  }

  /// Plays the first of [capture]'s [listeningParts] on the
  /// engine's audition voice (the Library's `Preview`), decoded by the engine's
  /// one decoder off the UI isolate. A take with no main-output part is refused
  /// with [EngineResult.invalid] before the engine.
  ///
  /// [stillWanted] is handed to the engine: a start the caller withdrew
  /// while it decoded never reaches the voice ([AuditionStart.cancelled]).
  Future<AuditionStart> startAudition(
    CaptureSummary capture, {
    bool Function()? stillWanted,
  }) async {
    final first = listeningParts(capture).firstOrNull;
    final path = first == null ? null : '${capture.path}/${first.file}';
    if (path == null || !File(path).existsSync()) {
      return const AuditionStart(result: EngineResult.invalid);
    }
    return (await _engine.auditionStartFile(
      path,
      stillWanted: stillWanted,
    )).toRepo;
  }

  /// The exports root's folder of saved audio (#1202).
  static const String savedAudioDirName = 'Saved audio';

  Future<String> _savedAudioDir() async =>
      '${await _exportsRoot()}/$savedAudioDirName';

  /// The files of the `Saved audio` folder, newest first. One that is no
  /// finished WAV is left out. Throws a [FileSystemException] when the folder
  /// is there and does not read.
  Future<List<SavedAudio>> listSavedAudio() async {
    final dir = Directory(await _savedAudioDir());
    if (!dir.existsSync()) return const [];
    return [
      for (final entity in dir.listSync())
        if (entity is File) ?_readSavedAudio(entity),
    ]..sort((a, b) {
      final byTime = b.savedAt.compareTo(a.savedAt);
      return byTime != 0 ? byTime : a.name.compareTo(b.name);
    });
  }

  /// Reads the header the engine's WAV writer leaves: `RIFF`/`WAVE`, `fmt `,
  /// then `data` and its size, 44 bytes in all.
  SavedAudio? _readSavedAudio(File file) {
    final name = _basename(file.path);
    if (name.startsWith('.') || !name.toLowerCase().endsWith('.wav')) {
      return null;
    }
    final Uint8List head;
    final DateTime savedAt;
    try {
      savedAt = file.lastModifiedSync();
      final raf = file.openSync();
      try {
        head = raf.readSync(44);
      } finally {
        raf.closeSync();
      }
    } on FileSystemException {
      return null;
    }
    if (head.length < 44) return null;
    String tag(int at) => String.fromCharCodes(head, at, at + 4);
    if (tag(0) != 'RIFF' || tag(8) != 'WAVE' || tag(36) != 'data') return null;
    final view = ByteData.sublistView(head);
    final frameBytes = view.getUint16(32, Endian.little);
    final sampleRate = view.getUint32(24, Endian.little);
    if (frameBytes == 0 || sampleRate == 0) return null;
    return SavedAudio(
      path: file.path,
      name: name.substring(0, name.length - 4),
      frames: view.getUint32(40, Endian.little) ~/ frameBytes,
      sampleRate: sampleRate,
      savedAt: savedAt,
    );
  }

  /// The path to save [frames] stereo float frames at under [name] in the
  /// `Saved audio` folder, which it creates.
  ///
  /// Throws [SavedAudioNameTaken] when a file has that name, in whatever
  /// case, and [SavedAudioNoSpace] when the file would not fit beside the
  /// space kept for recordings.
  Future<String> prepareSavedAudio(String name, {required int frames}) async {
    final dir = await _savedAudioDir();
    Directory(dir).createSync(recursive: true);
    final wanted = '$name.wav'.toLowerCase();
    for (final entity in Directory(dir).listSync()) {
      final taken = _basename(entity.path);
      if (taken.toLowerCase() == wanted) throw SavedAudioNameTaken(name);
      // Left by a save the power cut: one save runs at a time.
      if (entity is File && taken.endsWith('.wav.part')) entity.deleteSync();
    }
    final space = _engine.volumeSpace(dir);
    final bytes = 44 + frames * 2 * 4;
    if (space != null && space.freeBytes < bytes + (_reserveBytes ?? 0)) {
      throw const SavedAudioNoSpace();
    }
    return '$dir/$name.wav';
  }

  /// Deletes the saved file at [path], if there is one (the Library's
  /// confirmed Delete, or a save cancelled as it finished).
  ///
  /// Refused with [GuardRefused] while a copy reads it or the console shuts
  /// down, and with [ArgumentError] for a path outside the folder.
  Future<void> deleteSavedAudio(String path) async {
    if (_dirname(path) != await _savedAudioDir()) {
      throw ArgumentError.value(path, 'path', 'not saved audio');
    }
    final guard = _guards.enter(
      GuardKind.sessionWrite,
      GuardScope.internal(item: path),
      purpose: deletePurpose,
    );
    try {
      final file = File(path);
      if (file.existsSync()) file.deleteSync();
    } finally {
      guard.release();
    }
  }

  /// [buckets] absolute peaks over the saved file at [path], or null when it
  /// does not read.
  Future<Float32List?> readSavedAudioPeaks(
    String path, {
    int buckets = 256,
  }) async => File(path).existsSync()
      ? await _engine.filePeaks(path, buckets: buckets)
      : null;

  /// Plays the saved file at [path] as [startAudition] plays a take.
  Future<AuditionStart> auditionSavedAudio(
    String path, {
    bool Function()? stillWanted,
  }) async {
    if (!File(path).existsSync()) {
      return const AuditionStart(result: EngineResult.invalid);
    }
    return (await _engine.auditionStartFile(
      path,
      stillWanted: stillWanted,
    )).toRepo;
  }

  /// Whether a take's stems may still be being written: the engine's one
  /// render slot is busy, and the render writes `stems/` in place. The DAW
  /// project and the DAW package wait for it (#1178 Part 7 review,
  /// finding 4); the take's own parts are final and may go.
  bool get rendering => !renderProgress.done;

  /// The directory of the take whose stems are being rendered, or null. Tells
  /// a take whose stems are coming from one that has none.
  String? get renderingTake => rendering ? _renderDir : null;

  /// Whether the take in [dir] has the stems a render can give it (#1824).
  ///
  /// A take rendered before the lanes had their own stems has none, and one
  /// whose render lost some, as on a full drive, can still get them (SEG-327):
  /// both render again ([renderStems]). A take that lost a track's sound in a
  /// crash never has that track's stems, and is not rendered for them again.
  bool stemsRendered(String dir) => switch (_stemsIn(dir)) {
    _Stems.all || _Stems.allThereCanBe => true,
    _Stems.some || _Stems.none => false,
  };

  /// Renders the stems of the finished take in [dir] in the engine's render
  /// slot, as its finalize does, and waits for the render: polled every
  /// [poll], [onProgress] told its fraction done, and stopped (the render
  /// cancelled, removing what it had begun) as soon as [cancelled] says so.
  /// Returns whether the take has its stems afterwards: false when the
  /// render could not start (the slot is busy), read no manifest, was
  /// cancelled, wrote no index, or lost a stem it could have written.
  Future<bool> renderStems(
    String dir, {
    bool Function()? cancelled,
    void Function(double fraction)? onProgress,
    Duration poll = const Duration(milliseconds: 50),
  }) async {
    if (!_beginRender(dir)) return false;
    _notifyCapturesChanged();
    while (true) {
      final progress = renderProgress;
      if (progress.done) return !progress.failed && stemsRendered(dir);
      if (cancelled?.call() ?? false) {
        _cancelRender();
        return false;
      }
      onProgress?.call(progress.progressPercent / 100);
      await Future<void>.delayed(poll);
    }
  }

  /// [buckets] absolute peaks over [capture]'s main output as it is heard
  /// ([listeningParts]), streamed off the UI isolate through
  /// the engine's one decoder, the parts concatenated in proportion to their
  /// lengths; null when no part reads.
  Future<Float32List?> readPeaks(CaptureSummary capture, {int buckets = 256}) =>
      _readPeaks(capture.path, listeningParts(capture), buckets);

  Future<Float32List?> _readPeaks(
    String dir,
    List<CapturePart> parts,
    int buckets,
  ) async {
    final total = parts.fold<int>(0, (sum, p) => sum + p.frames);
    if (parts.isEmpty || total <= 0) return null;
    final out = Float32List(buckets);
    var filled = 0;
    var framesBefore = 0;
    for (final part in parts) {
      framesBefore += part.frames;
      final end = part == parts.last
          ? buckets
          : (framesBefore * buckets / total).round();
      final share = end - filled;
      if (share <= 0) continue;
      final path = '$dir/${part.file}';
      final peaks = File(path).existsSync()
          ? await _engine.filePeaks(path, buckets: share)
          : null;
      if (peaks == null) return null;
      out.setRange(filled, end, peaks);
      filled = end;
    }
    return out;
  }

  /// Which pedals the tracks and the live inputs of [take] had and what was
  /// done to them, read off
  /// the main isolate. None when the take does not read.
  Future<List<TakeSourcePedals>> readPedals(CaptureSummary take) =>
      _pedalsIn(take.path);

  // Static, so the isolate's closure captures nothing else.
  static Future<List<TakeSourcePedals>> _pedalsIn(String dir) =>
      Isolate.run(() => TakePedalsReader.read(dir));

  /// How many columns [takePicture] has.
  static const int pictureColumns = 512;

  /// The file a take's picture is kept in, one byte a column. The console's
  /// own: in no export and not in [companionFiles]. The picture of a
  /// listening copy is kept beside it, so it comes and goes with the copy it
  /// shows.
  static const String pictureName = 'picture.bin';

  /// Ends when the last picture asked for is done, however it went; null
  /// when none is under way.
  Future<void>? _lastPicture;

  /// The main output of [capture] as [pictureColumns] peaks, 0 to 255; null
  /// when no part reads.
  ///
  /// [readPeaks] goes through the whole recording, over a gigabyte for an
  /// hour, so the picture is kept in the take, and one is made at a time.
  /// [mayRead] is asked when its turn comes: false answers null and reads
  /// nothing. A picture already kept is given either way.
  Future<Uint8List?> takePicture(
    CaptureSummary capture, {
    bool Function()? mayRead,
  }) async {
    final kept = _keptPicture(capture);
    if (kept != null) return kept;
    final previous = _lastPicture;
    final done = Completer<void>();
    _lastPicture = done.future;
    if (previous != null) await previous;
    try {
      // The one before may have been this take's.
      return _keptPicture(capture) ??
          ((mayRead?.call() ?? true) ? await _makePicture(capture) : null);
    } finally {
      if (_lastPicture == done.future) _lastPicture = null;
      done.complete();
    }
  }

  /// Where the picture of [parts] is kept: beside them.
  String _pictureFolder(CaptureSummary capture, List<CapturePart> parts) =>
      _dirname('${capture.path}/${parts.firstOrNull?.file ?? ''}');

  Uint8List? _keptPicture(CaptureSummary capture) {
    try {
      final folder = _pictureFolder(capture, listeningParts(capture));
      final bytes = File('$folder/$pictureName').readAsBytesSync();
      return bytes.length == pictureColumns ? bytes : null;
    } on FileSystemException {
      return null; // none yet
    }
  }

  Future<Uint8List?> _makePicture(CaptureSummary capture) async {
    // Once: a copy can be made while the audio is read.
    final parts = listeningParts(capture);
    final peaks = await _readPeaks(capture.path, parts, pictureColumns);
    if (peaks == null) return null;
    final picture = Uint8List.fromList([
      // A take as played is recorded ahead of the limiter: a peak can pass 1.
      for (final peak in peaks) (peak.clamp(0, 1) * 255).round(),
    ]);
    try {
      await writeTakeFile(_pictureFolder(capture, parts), pictureName, picture);
    } on FileSystemException {
      // The drive is full, or the take was renamed or deleted meanwhile: the
      // picture is good, and made again the next time.
    }
    return picture;
  }

  /// Finalizes the take in [dir]. False when nothing readable says what it
  /// holds: it is then left as it is, every file kept.
  Future<bool> _finalize(
    String dir, {
    required PerformanceArmSnapshot? armSnapshot,
    required PerformanceDisarmSnapshot? disarmSnapshot,
    required bool live,
    DriveTake? onDrive,
  }) async {
    _finalizesInFlight++;
    try {
      // The sidecar, or null when it is missing (a cut before the drain's
      // first one was durable) or does not read: a crashing writer can leave
      // well-formed JSON with wrong types, whose decode casts raise [Error]s
      // rather than [FormatException]. The checkpoint can still say what the
      // take holds.
      Map<String, dynamic>? native;
      try {
        native = PerformanceManifest.fromJson(
          jsonDecode(await File('$dir/$manifestName').readAsString())
              as Map<String, dynamic>,
        ).native;
      } on Object {
        native = null;
      }
      // A capture from before #1198 (#1078): raw PCM, no parts and no take
      // id, or one whose conversion a cut interrupted. A take the drain
      // wrote as parts always carries its id, so a stray raw file beside its
      // parts never sends it here.
      final rawCapture =
          onDrive == null &&
          native != null &&
          (native['take_id'] == null || native[convertedFromRawKey] == true);
      if (rawCapture && _holdsRawPcm(dir)) {
        // Converted into parts a stream at a time in bounded memory;
        // anything short of a complete conversion leaves it unfinalized, its
        // raw files kept, for the next start.
        final streams = streamsOf(native);
        if (streams == null) {
          // A layout no conversion can trust.
          _warn(dir, 'not finalized: its channel layout does not read');
          return false;
        }
        final converted = await _convertLegacy(dir, native, streams);
        if (converted == null) return false; // said by the conversion
        native = converted;
      }

      // The parts as the durable record and the trust rule allow (D4):
      // sealed, every stream ending at the same frame. Null when the take's
      // shape cannot be known; it stays as it is for the next start. A take
      // converted from raw streams is already sealed and is kept exactly as
      // it was recorded, stream lengths included.
      final sidecar = native;
      if (onDrive == null && sidecar?[convertedFromRawKey] == true) {
        await _publishFinalized(dir, sidecar!, armSnapshot, disarmSnapshot);
        return true;
      }
      final storageIo = _storageIo;
      final bootId = _bootId();
      final reconciled = await Isolate.run(
        () => reconcileTake(
          dir: dir,
          native: sidecar,
          live: live,
          bootId: bootId,
          storageIo: storageIo(),
          onDrive: onDrive,
        ),
      );
      if (reconciled == null) {
        _warn(
          dir,
          'not finalized: its sidecar and checkpoint do not say what the '
          'take holds (missing or unreadable, a take id that does not match, '
          'or a stream the checkpoint does not list)',
        );
        return false;
      }
      final durable = await _publishFinalized(
        dir,
        _reconciledFields(native, reconciled),
        armSnapshot,
        disarmSnapshot ?? _keptDisarmSnapshot(dir, reconciled.frames),
      );
      // Finished on its drive for certain: Internal need not remember it. A
      // recovery still has its stems to render ([recoverDriveTakes]).
      final takeId = reconciled.takeId;
      if (durable && onDrive == null && takeId != null) {
        await _forgetDriveTake(takeId);
      }
      return true;
    } finally {
      // Decremented only after renderBegin: the render poll takes over
      // [arm]'s refusal from here with no uncovered gap between the two.
      _finalizesInFlight--;
      _wakeTakeWork();
    }
  }

  /// Writes [native] with the arm and disarm snapshots as the take's
  /// finalized manifest, then starts its offline render. Returns whether the
  /// manifest is durable.
  Future<bool> _publishFinalized(
    String dir,
    Map<String, dynamic> native,
    PerformanceArmSnapshot? armSnapshot,
    PerformanceDisarmSnapshot? disarmSnapshot,
  ) async {
    var resolvedArm = armSnapshot;
    Map<String, dynamic>? septemberArm;
    final armFile = File('$dir/$_armSnapshotFileName');
    if (resolvedArm == null && armFile.existsSync()) {
      // A read or a decode that fails throws: the take waits for the next
      // start, and for a build that can read it. One written before capture
      // destinations reads with the sidecar's channel layout, and is kept
      // as it was written (#1853).
      final json =
          jsonDecode(await armFile.readAsString()) as Map<String, dynamic>;
      resolvedArm = PerformanceArmSnapshot.fromJson(
        json,
        channelLayout: native['channel_layout'],
      );
      if (PerformanceArmSnapshot.writtenBeforeDestinations(json)) {
        septemberArm = json;
      }
    }

    final manifest = PerformanceManifest(
      slug: _basename(dir),
      finalized: true,
      native: native,
      armSnapshot: resolvedArm,
      disarmSnapshot: disarmSnapshot,
    ).toJson();
    if (septemberArm != null) manifest['armSnapshot'] = septemberArm;
    // A failed directory sync does not undo the finalize: the manifest is
    // in place, and if a power cut takes it back the next start finalizes
    // the take again.
    bool durable;
    try {
      durable = await _publishManifest(dir, manifest);
    } on FileSystemException {
      if (disarmSnapshot == null) rethrow;
      // The loops from the disarm took the drive's last space: the take
      // matters more than the stems that need them.
      _deleteEndLoops(dir);
      durable = await _publishManifest(dir, manifest);
    }
    if (!durable) _writeFailed.add(dir);
    for (final file in [armFile, File('$dir/$_disarmSnapshotFileName')]) {
      if (file.existsSync()) file.deleteSync();
    }

    // Kick off the offline render (dry stems, wet stems, master
    // reconstruction — parts 7-8, one render session covers all three):
    // fire-and-forget — the worker thread reads only from `dir` on disk from
    // here on, with no further dependency on this finalize call, so its
    // outcome is exposed purely via the poll-on-demand
    // `renderProgress`/`renderTrackStatuses` getters above rather than
    // awaited here. A failure to even START a
    // render (e.g. one is already running) is silently accepted — the
    // bundle itself is already complete and valid without its stems, which
    // is exactly the umbrella's partial-success posture applied one level up.
    _beginRender(dir);
    _notifyCapturesChanged();
    return durable;
  }

  /// The take the engine's render slot was last given, so a discard of that
  /// take can stop its render ([discardUnfinalized]).
  String? _renderDir;

  /// Set by [dispose]: background waits stop.
  bool _disposed = false;

  /// Starts the render of the take in [dir]; false when the slot is busy or
  /// its manifest does not read.
  bool _beginRender(String dir) {
    if (_held) {
      if (_renderHeldAt != null && !_retrying) return false;
      _renderHeldAt = 0;
      _retrying = false;
      _renderDir = dir;
      return true;
    }
    // A later try for another take gives way to a render that was asked for.
    _stopRetry();
    if (!_engine.renderBegin(dir).isOk) return false;
    _renderDir = dir;
    _interruptTakeWork();
    unawaited(_watchRender());
    return true;
  }

  /// Logs [why] about the take in [dir]: why it was not finalized or
  /// recovered (#1842), or what a start did to it.
  void _warn(String dir, String why) =>
      _log?.call('performance: ${_basename(dir)} $why');

  /// Writes every currently-settled lane's loop as a WAV directly into
  /// `<dir>/loops/`, and returns what it wrote by track, with the snapshot it
  /// holds for ([_describeLanes]). A track currently capturing
  /// (recording/overdubbing) is left out (D-SNAP): its buffer is being written
  /// by the audio thread and reading it would tear. So is a track whose last
  /// overdub is still being finished.
  ///
  /// The loops are read and written in blocks while the player plays on
  /// (SEG-300). A track that changed meanwhile is written again, so what is
  /// returned holds at that moment: the caller arms or disarms at once, with
  /// no other wait between.
  ///
  /// [atDisarm] is the disarm pass: its files are named `-end`, beside the arm
  /// pass's, because a stem plays both images.
  Future<(EngineSnapshot, Map<int, _WrittenLoops>)> _writeSettledLoops(
    String dir, {
    required bool atDisarm,
  }) async {
    final written = <int, _WrittenLoops>{};
    var driveFull = false;
    while (true) {
      final snapshot = _engine.snapshot();
      final stale = [
        for (final (channel, track) in snapshot.tracks.indexed)
          if (_isSettled(track) &&
              (written[channel]?.rev != _engine.trackAudioRev(channel) ||
                  written[channel]?.laneCount != track.lanes.length))
            channel,
      ];
      if (stale.isEmpty) {
        for (final MapEntry(key: channel, value: loops) in written.entries) {
          if (loops.lanes.containsKey(0) &&
              _isSettled(snapshot.tracks[channel])) {
            _engine.perfNoteLoop(channel, loops.rev);
          }
        }
        return (snapshot, written);
      }
      for (final channel in stale) {
        try {
          written[channel] = await _writeLoops(
            dir,
            channel,
            atDisarm: atDisarm,
            write: !driveFull,
          );
        } on HeldImageGone {
          // The track changed under the read: looked at again.
          await Future<void>.delayed(_changedLoopInterval);
        } on FileSystemException {
          if (!atDisarm) rethrow;
          // The take is still finalized. Its manifest names the loops that
          // are not there, so a stem that needs one is reported failed.
          driveFull = true;
          _deleteEndLoops(dir);
        }
      }
    }
  }

  static const Duration _changedLoopInterval = Duration(milliseconds: 16);

  /// Whether [track]'s loop can be read: nothing is recording over it, and no
  /// pass is still fading out after its punch-out (SEG-50).
  static bool _isSettled(TrackSnapshot track) =>
      track.state != engine.TrackState.recording &&
      track.state != engine.TrackState.overdubbing &&
      !track.layerInFlight;

  static String _loopName(int channel, int lane, {required bool atDisarm}) =>
      'loops/track$channel-lane$lane${atDisarm ? '-end' : ''}';

  /// Writes the loop of each lane of the settled track [channel] into [dir]
  /// and says what it wrote; without [write], only what it would have. Throws
  /// a [HeldImageGone] when the track changed before that.
  Future<_WrittenLoops> _writeLoops(
    String dir,
    int channel, {
    required bool atDisarm,
    required bool write,
  }) async {
    final snapshot = _engine.snapshot();
    final track = snapshot.tracks[channel];
    final lanes = <int, ({int frames, bool heard})>{};
    // Read before the loop is, so that a change since shows.
    final loops = _WrittenLoops(
      rev: _engine.trackAudioRev(channel),
      laneCount: track.lanes.length,
      lanes: lanes,
    );
    if (track.lanes.every((lane) => lane.lengthFrames <= 0)) return loops;
    if (!_isSettled(track)) throw const HeldImageGone();
    final hold = _engine.holdImage(
      channel,
      _engine.exportHistory(channel).undoCount,
    );
    try {
      for (final (lane, laneSnapshot) in track.lanes.indexed) {
        if (laneSnapshot.lengthFrames <= 0) continue;
        final clean = HeldImage(_engine, hold, lane: lane);
        if (clean.frames == 0) continue;
        // What the player heard (#1713): the wet stem plays it where the lane
        // played it. Of the same image as the clean take, so the two stand
        // frame for frame.
        final heard = HeldImage(_engine, hold, lane: lane, heard: true);
        lanes[lane] = (
          frames: clean.frames,
          heard: heard.frames == clean.frames,
        );
        if (!write) continue;
        final name = _loopName(channel, lane, atDisarm: atDisarm);
        for (final (suffix, image) in [
          ('', clean),
          if (heard.frames == clean.frames) ('-heard', heard),
        ]) {
          final file = File('$dir/$name$suffix.wav');
          file.parent.createSync(recursive: true);
          // Flushed: the sync of the file is what writes its size into its
          // entry on vfat (#1801).
          await WavCodec.writeFloat32(
            file,
            image.writeTo,
            frames: image.frames,
            sampleRate: snapshot.sampleRate,
            channels: image.channels,
          );
        }
      }
    } finally {
      _engine.releaseHold(hold);
    }
    // The files' entries in `loops/`, and `loops/` itself in the take, are
    // written back about 30 s later otherwise: a stick pulled before that
    // loses them (#1801).
    if (write && lanes.isNotEmpty) {
      try {
        _io
          ..syncDirectory('$dir/loops')
          ..syncDirectory(dir);
      } on Object {
        // The loops are in place; a pulled drive may not keep them.
      }
    }
    return loops;
  }

  /// Metadata for the tracks of [snapshot], their loops [written]
  /// ([_writeSettledLoops]). One that is capturing has `deferred: true` lanes.
  ///
  /// The arm gives the [chains], and has every active lane, including those of
  /// empty tracks that can be restored during capture. Without them it is the
  /// disarm pass, which has each track's settled take id on its lane-0 entry
  /// as `takeId` (#819): the offline renderer reads it only from
  /// `disarmSnapshot.tracks`.
  List<PerformanceTrackSnapshot> _describeLanes(
    EngineSnapshot snapshot,
    Map<int, _WrittenLoops> written, {
    PerformanceChains? chains,
    Map<int, String> names = const {},
  }) {
    final atDisarm = chains == null;
    final tracks = <PerformanceTrackSnapshot>[];
    for (var channel = 0; channel < snapshot.tracks.length; channel++) {
      final track = snapshot.tracks[channel];
      final capturing = !_isSettled(track);
      final lanes = <PerformanceLaneSnapshot>[];
      for (var laneIndex = 0; laneIndex < track.lanes.length; laneIndex++) {
        final lane = track.lanes[laneIndex];
        final laneChain = chains == null
            ? null
            : _laneChain(chains, channel, laneIndex);
        if (capturing || (!atDisarm && lane.lengthFrames <= 0)) {
          lanes.add(
            PerformanceLaneSnapshot(
              lane: laneIndex,
              lengthFrames: 0,
              deferred: true,
              effects: laneChain?.effects ?? const [],
              chainEnabled: laneChain?.chainEnabled ?? true,
              volume: lane.volume,
              pan: lane.pan,
              muted: lane.muted,
              outputMask: lane.outputMask,
            ),
          );
          continue;
        }
        final loop = written[channel]?.lanes[laneIndex];
        if (loop == null) continue;
        final name = _loopName(channel, laneIndex, atDisarm: atDisarm);
        lanes.add(
          PerformanceLaneSnapshot(
            lane: laneIndex,
            lengthFrames: loop.frames,
            deferred: false,
            pcmFile: '$name.wav',
            heardFile: loop.heard ? '$name-heard.wav' : null,
            playsClean: loop.heard && lane.source == LaneSource.clean,
            effects: laneChain?.effects ?? const [],
            chainEnabled: laneChain?.chainEnabled ?? true,
            volume: lane.volume,
            pan: lane.pan,
            muted: lane.muted,
            outputMask: lane.outputMask,
            // Take identity (#819): lane 0 of the DISARM pass carries the
            // track's settled take id so the offline renderer can anchor this
            // disarm image by identity. Presence-keyed (written only when > 0);
            // never stamped on the arm pass, which the renderer never reads it
            // from.
            takeId: atDisarm && laneIndex == 0 ? track.settledTakeId : 0,
          ),
        );
      }
      if (lanes.isEmpty) continue;
      tracks.add(
        PerformanceTrackSnapshot(
          channel: channel,
          state: track.state.toRepo,
          volume: track.volume,
          muted: track.muted,
          solo: track.solo,
          multiple: track.multiple,
          anchorLap: track.anchorLap,
          lanes: lanes,
          name: _givenName(names[channel]),
        ),
      );
    }
    return tracks;
  }

  /// Deletes the loops the disarm pass wrote in [dir], to free their space.
  static void _deleteEndLoops(String dir) {
    try {
      for (final file in Directory('$dir/loops').listSync()) {
        if (file is File &&
            (file.path.endsWith('-end.wav') ||
                file.path.endsWith('-end-heard.wav'))) {
          file.deleteSync();
        }
      }
    } on FileSystemException {
      // The drive is gone.
    }
  }

  /// [name] trimmed, or `null` when there is none to keep.
  static String? _givenName(String? name) {
    final trimmed = name?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Lane [lane] of [channel]'s chain among [chains], or `null` when the rig
  /// defines none there (an all-default lane: dry and engaged).
  PerformanceLaneChain? _laneChain(
    PerformanceChains chains,
    int channel,
    int lane,
  ) {
    for (final c in chains.laneChains) {
      if (c.channel == channel && c.lane == lane) return c;
    }
    return null;
  }

  List<Map<String, dynamic>> _monitorsJson(PerformanceChains chains) => [
    for (final m in chains.monitors)
      {
        'input': m.input,
        'enabled': m.enabled,
        'outputMask': m.outputMask,
        'volume': m.volume,
        'muted': m.muted,
        // Omitted while engaged, like every other chain flag in the manifest.
        if (!m.chainEnabled) 'chainEnabled': false,
        'effects': [for (final e in m.effects) e.toJson()],
      },
  ];

  /// The sidecar fields of a finalized take from [reconciled]: its parts,
  /// overs and identity, and `capture_frames` set to the frames every
  /// stream holds, so a render or an export never lays out more than the
  /// audio (#727). A take with no part keeps its `capture_frames`.
  /// [native] is null when the sidecar was lost: the fields the checkpoint
  /// cannot give (capture overruns and gaps) are then empty. When only the
  /// checkpoint was trusted, as it always is without a sidecar, the layers
  /// and the lost log entries are those it lists: nothing syncs the sidecar
  /// while a take runs, so it can be older or newer than the files. A layer
  /// only the sidecar lists is counted as dropped.
  Map<String, dynamic> _reconciledFields(
    Map<String, dynamic>? native,
    ReconciledTake reconciled,
  ) {
    final takeId = reconciled.takeId;
    // A take with no id has no part either; its fields stand as they are.
    if (takeId == null) return native!;
    final checkpoint = reconciled.checkpoint;
    final fields = <String, dynamic>{
      ...native ??
          {
            'sample_rate': reconciled.sampleRate,
            'channel_layout': {
              'master_channels': reconciled.streams.first.channels,
              'captured_inputs': [
                for (final s in reconciled.streams.skip(1))
                  if (s.stream < PerfTarget.rawStreamBase) s.stream - 1,
              ],
              'raw_inputs': [
                for (final s in reconciled.streams)
                  if (s.stream >= PerfTarget.rawStreamBase)
                    s.stream - PerfTarget.rawStreamBase,
              ],
            },
            // Overwritten below by what the parts hold, when there are any.
            'capture_frames': checkpoint?.frames ?? 0,
            'overrun_count': 0,
            'zero_filled_frames': 0,
            'overrun_gaps': const <dynamic>[],
          },
      // With no part on disk the stems still render to the captured
      // length, so it is kept.
      if (reconciled.parts.isNotEmpty) 'capture_frames': reconciled.frames,
      'take_id': takeId,
      'encoding': TakeCheckpoint.encoding,
      'overs': reconciled.parts.fold<int>(0, (sum, p) => sum + p.overs),
      'parts': [for (final p in reconciled.parts) p.toJson()],
    };
    if (checkpoint != null && !reconciled.trustedFiles) {
      final durable = {for (final l in checkpoint.layers) l['filename']};
      final listed = fields['layers'];
      final dropped = [
        if (listed is List<dynamic>)
          for (final l in listed)
            if (l is! Map || !durable.contains(l['filename'])) l,
      ].length;
      fields['layers'] = checkpoint.layers;
      if (dropped > 0) {
        final before = fields['layers_dropped'];
        fields['layers_dropped'] = (before is int ? before : 0) + dropped;
      }
      // The renderer fails every stem of a log with a hole.
      fields.remove('log_overruns');
      if (checkpoint.logOverruns > 0) {
        fields['log_overruns'] = checkpoint.logOverruns;
      }
    }
    return fields;
  }

  /// A raw stream file the drain wrote before #1198.
  static final _rawPcmFile = RegExp(r'^(master|input-\d+)\.pcm$');

  /// Whether [dir] still holds a raw stream of a capture from before #1198.
  bool _holdsRawPcm(String dir) =>
      Directory(dir)
          .listSync()
          .any((e) => e is File && _rawPcmFile.hasMatch(_basename(e.path)));

  /// Converts a capture from before #1198 into float parts (#1078): each
  /// raw stream in turn is copied into parts on a background isolate, a
  /// megabyte at a time; the parts are digested, synced and listed in an
  /// interim sidecar published durably, and only then is that stream's raw
  /// file removed. So the conversion needs room for the largest stream
  /// only, and a cut anywhere leaves either the raw file or its listed
  /// parts. Returns the sidecar fields with the parts listed, or null when
  /// the take must stay as it is: too little space (nothing is touched),
  /// an interim sidecar that does not read, or a failed write (that stream's
  /// new parts are deleted and its raw file kept).
  Future<Map<String, dynamic>?> _convertLegacy(
    String dir,
    Map<String, dynamic> native,
    List<({int stream, int channels})> streams,
  ) async {
    final sampleRate = native['sample_rate'];
    if (sampleRate is! int || sampleRate < 1) {
      _warn(dir, 'not converted: its sample rate does not read');
      return null;
    }
    final takeHex = native['take_id'];
    final takeId = takeHex is String && _takeIdHex.hasMatch(takeHex)
        ? _hexBytes(takeHex)
        : _mintTakeId();
    final List<TakePart> parts;
    try {
      parts = [
        for (final entry in native['parts'] as List<dynamic>? ?? const [])
          TakePart.fromJson(entry as Map<String, dynamic>),
      ];
    } on Object {
      // An interim list that does not read: never guess.
      _warn(dir, 'not converted: its listed parts do not read');
      return null;
    }

    final pending = <({int stream, int channels})>[];
    for (final s in streams) {
      final pcm = File('$dir/${legacyPcmName(s.stream)}');
      final listed = parts.where((p) => p.stream == s.stream).toList();
      final done =
          listed.isNotEmpty &&
          listed.every((p) {
            final f = File('$dir/${p.file}');
            return f.existsSync() && f.lengthSync() == p.bytes;
          });
      if (done) {
        // Converted and recorded before a cut; only the removal was lost.
        if (pcm.existsSync()) pcm.deleteSync();
      } else if (pcm.existsSync()) {
        pending.add(s);
      } else if (listed.isNotEmpty) {
        // Listed parts gone and no raw file: keep for a look.
        _warn(
          dir,
          'not converted: stream ${s.stream} has neither its listed parts '
          'nor its raw file',
        );
        return null;
      }
    }

    // What a cut conversion left unlisted goes first, so its room counts.
    for (final s in pending) {
      _deleteStrayParts(dir, s.stream);
      parts.removeWhere((p) => p.stream == s.stream);
    }
    final format = [
      for (final s in pending)
        RecordingFormat(
          sampleRate: sampleRate,
          channels: s.channels,
          partBytes: _partBytes,
        ),
    ];
    var largest = 0;
    for (var i = 0; i < pending.length; i++) {
      final length = File('$dir/${legacyPcmName(pending[i].stream)}')
          .lengthSync();
      final frames = length ~/ format[i].frameBytes;
      final need =
          format[i].bytesToAppend(frames) +
          (frames == 0 ? RecordingFormat.headerBytes : 0);
      if (need > largest) largest = need;
    }
    // The conversion keeps the reserve a take keeps, so it never fills the
    // volume the console runs from.
    final space = _engine.volumeSpace(dir);
    if (space != null && space.freeBytes < largest + (_reserveBytes ?? 0)) {
      _warn(
        dir,
        'not converted: it needs ${largest + (_reserveBytes ?? 0)} bytes '
        'free and the volume has ${space.freeBytes}',
      );
      return null;
    }

    var out = native;
    for (final s in pending) {
      final pcm = '$dir/${legacyPcmName(s.stream)}';
      final partBytes = _partBytes;
      final List<TakePart> written;
      try {
        written = await Isolate.run(
          () => convertRawStream(
            pcmPath: pcm,
            dir: dir,
            stream: s.stream,
            channels: s.channels,
            sampleRate: sampleRate,
            takeId: takeId,
            partBytes: partBytes,
          ),
        );
      } on Object catch (error) {
        // Its parts are already gone; the raw file stays.
        _warn(dir, 'not converted: stream ${s.stream} failed: $error');
        return null;
      }
      try {
        for (final part in written) {
          final sha = await _digestPayload(
            _storageIo,
            '$dir/${part.file}',
            part.bytes - RecordingFormat.headerBytes,
          );
          if (sha == null) throw FileSystemException('unreadable', part.file);
          parts.add(
            TakePart(
              stream: part.stream,
              index: part.index,
              file: part.file,
              frames: part.frames,
              bytes: part.bytes,
              overs: part.overs,
              sha256: sha,
            ),
          );
        }
        _io.syncDirectory(dir);
        final listed = {
          ...native,
          'take_id': _hex(takeId),
          'encoding': TakeCheckpoint.encoding,
          'overs': parts.fold<int>(0, (sum, p) => sum + p.overs),
          'parts': [for (final p in _ordered(parts)) p.toJson()],
          convertedFromRawKey: true,
        };
        final synced = await _publishManifest(dir, {
          ...listed,
          'slug': _basename(dir),
          'finalized': false,
        });
        // Listed but perhaps not durably: the parts stand, and so does the
        // raw file, until a later start can make the listing durable.
        if (!synced) {
          _warn(dir, 'not converted: its interim sidecar did not sync');
          return null;
        }
        out = listed;
      } on Object catch (error) {
        _warn(
          dir,
          'not converted: stream ${s.stream} could not be listed: $error',
        );
        for (final part in written) {
          final f = File('$dir/${part.file}');
          if (f.existsSync()) f.deleteSync();
        }
        return null;
      }
      File(pcm).deleteSync();
    }
    return out;
  }

  /// Deletes every part file of [stream] in [dir]: what a conversion cut
  /// short left before it could list them.
  void _deleteStrayParts(String dir, int stream) {
    final prefix = partFilePrefix(stream);
    for (final entity in Directory(dir).listSync()) {
      final name = _basename(entity.path);
      if (entity is File &&
          name.startsWith(prefix) &&
          _partFile.hasMatch(name)) {
        entity.deleteSync();
      }
    }
  }

  /// [parts] in playback order: stream by stream, each by index.
  static List<TakePart> _ordered(List<TakePart> parts) => [...parts]
    ..sort(
      (a, b) => a.stream != b.stream
          ? a.stream.compareTo(b.stream)
          : a.index.compareTo(b.index),
    );

  /// The SHA-256 of [dataBytes] of the part at [path] after its header, on a
  /// background isolate through [storageIo]; null when it cannot be read
  /// whole. Static, so the isolate's closure captures nothing else.
  static Future<String?> _digestPayload(
    StorageIo Function() storageIo,
    String path,
    int dataBytes,
  ) => Isolate.run(
    () => switch (storageIo().digestFile(
      path,
      offset: RecordingFormat.headerBytes,
      length: dataBytes,
    )) {
      FileDigested(:final sha256) => sha256,
      _ => null,
    },
  );

  /// Writes [json] as [dir]'s `performance.json` through [_replaceFile],
  /// then syncs it and the directory ([_syncRenamed]). A reader sees the old
  /// sidecar or the new one. Throws, leaving the old sidecar and no
  /// temporary file, when the write or the rename fails. Returns whether the
  /// syncs also succeeded, which is what makes the new sidecar survive a
  /// power cut or a pulled drive; when they did not, the new sidecar is
  /// already in place.
  Future<bool> _publishManifest(String dir, Map<String, dynamic> json) async {
    final path = '$dir/$manifestName';
    await _replaceFile(
      path,
      '.publishing',
      (pending) => pending.writeAsString(
        const JsonEncoder.withIndent('  ').convert(json),
        flush: true,
      ),
    );
    return _syncRenamed(dir, path);
  }

  /// Writes [bytes] as the file [name] in the take at [dir] (#1178 Part 7:
  /// the DAW project), as one durable replacement: a temporary file, flushed
  /// and renamed over [name] ([_replaceFile]), then the file and [dir]
  /// synced, so a drive pulled once this returns keeps the whole file
  /// (#1801). A write cut short (a full disk) leaves the previous file or
  /// none, never a truncated one. Throws what the write, the rename or a
  /// sync throws; after a failed sync the new file is in place but may not
  /// survive a pulled drive.
  Future<void> writeTakeFile(String dir, String name, List<int> bytes) async {
    final path = '$dir/$name';
    await _replaceFile(
      path,
      '.tmp',
      (pending) => pending.writeAsBytes(bytes, flush: true),
    );
    _io
      ..syncFile(path)
      ..syncDirectory(dir);
  }

  /// Writes a finished take's DAW project into its bundle at [dir]:
  /// `project.als` (the Ableton Live Set over the rendered stems), the empty
  /// [liveProjectInfoFolder] that makes the bundle a Live Project, so Live
  /// saves the set in place (#1837), and `fx-chains.txt`, all read from the
  /// bundle's own [manifestName]. No engine, no render and no audio writes.
  ///
  /// The one writer of these files (plan D13, #1178 Part 7): the capture
  /// pipeline calls it when a take's render finishes, and the Library's
  /// `DAW project` action and the DAW package export call it for a finished
  /// take. Returns the Live Set's tracks (empty when the manifest does not
  /// read). Throws what the write throws, so each caller decides what a
  /// failure means: a full volume must not take a finished take's completion
  /// down with it, while the Library reports it.
  ///
  /// The tempo comes from the manifest (#281): the capture's own disarm-time
  /// tempo (arm-time for a crash salvage), or 120 BPM for a bundle with none.
  ///
  /// The set reads the take's stems through their index (#1824). A take with
  /// no index (its render failed, or it was rendered before the lanes had
  /// stems of their own) would get a set with no stems, so when the bundle
  /// already holds a project this throws [StemsNotRendered] and leaves that
  /// project as it is: the caller renders the stems first.
  ///
  /// Both files go through [writeTakeFile]: a write cut short leaves the
  /// previous file or none, and a take on a USB stick keeps the whole file,
  /// and the info folder made before it, when the stick is pulled once this
  /// returns (#1801).
  Future<List<DawTrack>> writeDawProject(String dir) async {
    if (!File('$dir/stems/stems.json').existsSync() &&
        File('$dir/project.als').existsSync()) {
      throw StemsNotRendered(dir);
    }
    final project = DawManifestReader.read(dir);
    // Live cannot open a set with no tracks, so a take with nothing recorded
    // gets no project, and one an earlier version wrote for it is removed.
    final info = Directory('$dir/$liveProjectInfoFolder');
    final set = File('$dir/project.als');
    final had = set.existsSync();
    if (project != null && project.tracks.isNotEmpty) {
      // The folder first: a create that fails leaves the project as it was.
      await info.create();
      await writeTakeFile(dir, 'project.als', buildAls(project));
    } else if (project != null) {
      if (had) await set.delete();
      if (info.existsSync()) await info.delete(recursive: true);
    }
    if (set.existsSync() != had) _notifyCapturesChanged();
    final chains = FxChainsWriter.render(dir);
    if (chains != null) {
      await writeTakeFile(dir, 'fx-chains.txt', utf8.encode(chains));
    }
    return project?.tracks ?? const [];
  }

  /// Writes [path] through a temporary file, [path] with [suffix], that
  /// [write] fills and flushes, then renames over [path]. Throws, leaving
  /// whatever was at [path] and no temporary file, when the write or the
  /// rename fails.
  static Future<void> _replaceFile(
    String path,
    String suffix,
    Future<File> Function(File pending) write,
  ) async {
    final pending = File('$path$suffix');
    try {
      await write(pending);
      await pending.rename(path);
    } on Object {
      try {
        if (pending.existsSync()) pending.deleteSync();
      } on FileSystemException {
        // The volume may be gone; the temporary file is never read.
      }
      rethrow;
    }
  }

  /// Makes the file at [path], just renamed into [dir], durable: the file
  /// first, then [dir]. On vfat a rename writes the new entry with size 0
  /// and first cluster 0 (when it replaces a file, the old file's), and only
  /// the renamed file's own inode fills them in: a directory sync does not
  /// write it, a sync of the file does. A stick pulled after a directory sync
  /// alone kept the file at 0 bytes (#1801). Returns whether both syncs
  /// succeeded.
  bool _syncRenamed(String dir, String path) {
    try {
      _io
        ..syncFile(path)
        ..syncDirectory(dir);
      return true;
    } on Object {
      // Whatever failed, the file is already in place.
      return false;
    }
  }

  /// Creates the directory at [path] and the parents it is missing, then
  /// syncs the parent of each directory it created, bottom up: a new
  /// directory's entry is in its parent, and on vfat the parent's entries
  /// are written back about 30 s later otherwise, so a short take on a stick
  /// pulled once it finished could lose its whole folder (#1801). The syncs
  /// are best effort, as for a renamed directory.
  Future<void> _createDurably(String path) async {
    final missing = <String>[];
    for (var p = path; !Directory(p).existsSync(); p = _dirname(p)) {
      missing.add(p);
      if (_dirname(p) == p) break;
    }
    await Directory(path).create(recursive: true);
    try {
      for (final made in missing) {
        _io.syncDirectory(_dirname(made));
      }
    } on Object {
      return; // in place; a pulled drive may not keep the new folder
    }
  }

  /// Makes the directory at [path], just renamed, durable under its new
  /// name: the directory itself, whose sync writes its new entry (on vfat
  /// the rename leaves it at first cluster 0, so the folder would read as
  /// empty), then its parent (#1801). Best effort: the rename stands either
  /// way.
  void _syncRenamedDirectory(String path) {
    try {
      _io
        ..syncDirectory(path)
        ..syncDirectory(_dirname(path));
    } on Object {
      return; // in place; a pulled drive may not keep the new name
    }
  }

  static final RegExp _takeIdHex = RegExp(r'^[0-9a-f]{32}$');

  static Uint8List _mintTakeId() {
    final random = Random.secure();
    return Uint8List.fromList([
      for (var i = 0; i < PerfTarget.takeIdBytes; i++) random.nextInt(256),
    ]);
  }

  static Uint8List _hexBytes(String hex) => Uint8List.fromList([
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ]);

  static String _hex(Uint8List bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  void _releaseCaptureGuard() {
    _captureGuard?.release();
    _captureGuard = null;
  }

  /// A part file the drain names: `master-001.wav`, `input-3-002.wav`,
  /// `input-raw-3-002.wav`.
  static final _partFile = RegExp(
    r'^(master|input-\d+|input-raw-\d+)-\d{3}\.wav$',
  );

  String _basename(String path) =>
      path.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).last;

  /// Releases the status stream. Does not disarm — callers that own the
  /// engine lifecycle are responsible for disarming before disposal.
  void dispose() {
    _disposed = true;
    _listeningCopies.dispose();
    _remadeSounds.dispose();
    unawaited(_statusController.close());
    unawaited(_armRefusals.close());
    unawaited(_capturesChanged.close());
  }
}

/// A hold on [PerformanceRepository.arm] from
/// [PerformanceRepository.holdArm]; [release] lets arming through again.
final class PerformanceArmHold {
  new _(this._onRelease);

  final void Function() _onRelease;
  bool _released = false;

  /// Ends this hold. Releasing it again does nothing.
  void release() {
    if (_released) return;
    _released = true;
    _onRelease();
  }
}

/// The loops of a track a performance recording has written, by lane.
class _WrittenLoops {
  const new({required this.rev, required this.laneCount, required this.lanes});

  /// The track's content revision they are of.
  final int rev;

  /// How many lanes the track had.
  final int laneCount;

  /// The length of each lane's loop, and whether its heard image is there too.
  final Map<int, ({int frames, bool heard})> lanes;
}

/// What a take has of its stems.
enum _Stems {
  /// None: it was not rendered, or its render wrote no index.
  none,

  /// Some. A render lost the others, and the next one can write them.
  some,

  /// Some, and no render can give it the others.
  allThereCanBe,

  /// Every one.
  all,
}
