import 'dart:async';
import 'dart:io';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:storage_repository/storage_repository.dart';

part 'performance_recorder_state.dart';

/// Drives performance-recording's full app-facing lifecycle: arming/disarming
/// [PerformanceRepository], the offline render + `.als`/`fx-chains.txt`
/// pipeline once a capture finalizes, and kicking off boot-time silent
/// crash-recovery salvage (D-SALVAGE, #679).
///
/// State transitions for a *live* arm/disarm are driven reactively off
/// [PerformanceRepository.captureStatus] rather than from [toggleArm]'s own
/// call sites — `SessionCubit` also calls [PerformanceRepository.disarm]
/// directly (auto-disarm-before-load), and this cubit must reflect that too.
/// Boot-salvage ([load]) is the one path the status stream never reports
/// (`recoverCapture` has no live session to disarm) — deliberately: it runs
/// silently in the repository's background, emitting no state at all.
///
/// The manifest → `DawProject` mapping stays inside `daw_export`
/// (`DawManifestReader`), and the repository writes the project
/// ([PerformanceRepository.writeDawProject]); this cubit only decides *when*
/// to call it.
class PerformanceRecorderCubit({
  required PerformanceRepository performance,

  /// How often [PerformanceRecorderArmed.elapsed] refreshes while armed.
  final Duration _armedTickInterval = const Duration(milliseconds: 250),

  /// How often [PerformanceRepository.renderProgress] is polled after
  /// disarm.
  final Duration _renderPollInterval = const Duration(milliseconds: 200),

  /// How long [takeDelivered] waits for a render whose percent stands still.
  /// One percent of the longest take is several hundred MB, minutes of work
  /// on a slow stick.
  final Duration _renderStallLimit = const Duration(minutes: 10),
  final DateTime Function() _now = DateTime.now,
  // The editor's bloc parser reads this nullable parameter as a method.
  // ignore: prefer_void_public_cubit_methods
  Future<int?> Function(String path)? freeSpaceBytes,
  final PerformanceChains Function() _currentChains = _noChains,
  final PerformanceNames Function() _currentNames = _noNames,
  final bool Function() _takeLocked = _neverLocked,
  final StorageRepository? _storage,
  final StorageDestination Function() _destination = _internal,
}) extends Cubit<PerformanceRecorderState> {
  /// Creates a [PerformanceRecorderCubit] driving [performance].
  ///
  /// [_armedTickInterval] paces the [PerformanceRecorderArmed] elapsed-time
  /// readout; [_renderPollInterval] paces polling
  /// [PerformanceRepository.renderProgress] after a disarm. [_now] supplies
  /// the double-press-guard clock; injectable for deterministic tests.
  ///
  /// [freeSpaceBytes] answers "how much room is left on this volume", and
  /// defaults to the free half of [PerformanceRepository.volumeSpace], a
  /// `statvfs` through the engine. It used to shell out to `df`, and that
  /// turned out to be the single most expensive thing on the appliance's
  /// real-time path: a capture re-checks its volume every twenty ticks,
  /// `Process.run` is fork() + exec(), and fork() holds the process's
  /// `mmap_lock` for write for milliseconds while it copies a 1.7 GB address
  /// space's page tables. On the Pi 5 bench every audible dropout landed
  /// within 3 ms of one of those forks (#806).
  /// Still injectable, and still narrow — the tests that model a filling disk
  /// pass their own function and are unaffected.
  ///
  /// The `.als` export's tempo needs no dependency here at all (#281):
  /// `performance.json` persists the tempo D6 had locked in by disarm
  /// (`PerformanceDisarmSnapshot.tempoBpm`, arm-time copy for crash
  /// salvage), and `DawManifestReader.read` resolves it from the manifest
  /// itself — falling back to its own fixed 120 BPM for a bundle carrying
  /// none (written before the field existed, or captured with no tempo set),
  /// where the live transport tempo at export time would be an arbitrary
  /// value unrelated to the take anyway.
  ///
  /// [_currentChains] resolves the REAL lane/monitor effect chains and
  /// master-limiter state to stamp into the arm snapshot
  /// ([PerformanceRepository.arm]'s `chains`), read fresh at each arm — a
  /// narrow function dependency (matching [_now]/[freeSpaceBytes]'s own
  /// pattern here), since the mapping
  /// from the live rig lives in the session feature rather than in this cubit.
  /// Defaults to the empty snapshot (what every call site passed before this
  /// was wired); the composition root (`lib/app/view/app.dart`) supplies
  /// `performanceChainsFromLooper` over the live `LooperRepository`.
  /// [_currentNames] resolves what the player calls each track and input,
  /// read at each arm the same way (#1799).
  ///
  /// [_storage] and [_destination] are where a take may go (#1177 Part 6):
  /// [_destination] is read at each arm (the recorder's `Save to`), and a take
  /// on a USB drive holds a `recording` lease on it from the arm until it is
  /// finalized, so the drive cannot be ejected under it; the lease failing
  /// (the drive pulled) ends the take as [PerformanceStopReason.volumeLost].
  /// Without [_storage] every take goes to Internal.
  this : super(const PerformanceRecorderIdle()) {
    _statusSubscription = _performance.captureStatus.listen(_onStatus);
    _refusalSubscription = _performance.armRefusals.listen(_onArmRefused);
    _volumesSubscription = _storage?.volumes.listen(
      (_) => unawaited(_recoverDriveTakes()),
    );
  }

  /// The default `currentChains`: an empty rig, which is what
  /// [PerformanceRepository.arm] already assumes when given nothing.
  static PerformanceChains _noChains() => const PerformanceChains();

  /// The default `currentNames`: nothing named.
  static PerformanceNames _noNames() => const PerformanceNames();

  static bool _neverLocked() => false;

  static StorageDestination _internal() => const StorageDestination.internal();

  /// Where a take on a USB drive goes on it, as the Library lays a drive out.
  static const String usbPerformancesDirectory = 'Segno/Performances';

  /// Recording room left above [PerformanceRepository.minimumFreeBytesToArm]
  /// below which [PerformanceRecorderArmed.lowDiskWarning] is set (D-FAIL).
  ///
  /// A warning only. The take itself stops in the engine, at the last whole
  /// frame every stream can hold above the destination's reserve (#1198), so
  /// nothing here races the disk: the engine counts every byte it writes.
  static const int lowDiskThresholdBytes =
      PerformanceRepository.lowDiskThresholdBytes;

  /// Armed ticks between free-space samples for the warning: at 20 the
  /// volume is read every ~5 s, far finer than a disk fills.
  static const int _diskCheckEveryTicks = 20;

  final PerformanceRepository _performance = performance;
  final Future<int?> Function(String path) _freeSpaceBytes =
      freeSpaceBytes ??
      ((path) async => performance.volumeSpace(path)?.freeBytes);

  /// The `recording` lease a take on a USB drive holds, and that drive's
  /// label for the armed readout.
  HeldLease? _lease;
  String? _leaseLabel;

  late final StreamSubscription<PerformanceCaptureStatus> _statusSubscription;
  late final StreamSubscription<PerformanceArmRefusal> _refusalSubscription;
  StreamSubscription<List<RemovableVolume>>? _volumesSubscription;
  Timer? _driveRetry;
  bool _drivesChanged = false;
  Future<void>? _driveRecovery;

  /// Whether Internal's recovery is still to run or is running: a drive's
  /// waits for it, as the two would compete for the one render.
  bool _salvaging = true;
  Timer? _armedTicker;
  Timer? _renderPoller;
  Timer? _recoveringPoller;
  String? _captureDir;
  DateTime? _armedAt;
  bool _lowDiskAtArm = false;
  int _ticksSinceDiskCheck = 0;
  bool _finishingSelfStop = false;

  /// Capture statuses heard so far, by which a wait knows of a later one.
  int _statuses = 0;

  /// Whether any armed tick saw dropped capture frames — see
  /// [PerformanceRecorderCompleted.hadGlitch]. Reset on every arm.
  bool _sawOverrun = false;

  /// How long the finished capture ran, measured in [_afterFinalized] —
  /// `Completed` is emitted later, from [_finishRender], by which point
  /// `_armedAt` is already gone.
  Duration? _completedDuration;

  /// The last path segment — captures live in a folder named after the take.
  static String _basename(String path) =>
      path.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).last;

  /// The last take armed, kept after it is delivered or fails, and the lease
  /// it held on its USB drive.
  String? _takeDir;
  HeldLease? _takeLease;

  /// The last take discarded as too short: [finishTake] has nothing to save
  /// there, whatever the state shows since.
  String? _discardedDir;

  /// The takes [finishTake] was asked for and has not seen saved, by folder.
  final Map<String, _TakeEnd> _ends = {};

  /// Whether [finishTake] is ending the take: it is then kept however short.
  bool _keepTake = false;

  /// Why this capture stopped, when the cubit itself stopped it. Preferred
  /// over the manifest's marker, which only the engine's own self-stop writes.
  PerformanceStopReason? _stopReason;

  /// Whether the take this cubit is delivering stopped on its own (#1767).
  bool get _stoppedOnItsOwn =>
      _stopReason == PerformanceStopReason.idle ||
      _stopReason == PerformanceStopReason.lengthLimit;

  /// Whether a session change ended the take this cubit is delivering, read
  /// from the repository when its finalize starts.
  bool _endedBySessionChange = false;
  bool _loaded = false;

  /// Refused arms so far; see [PerformanceRecorderIdle.refusal].
  int _refusals = 0;

  /// Keeps [PerformanceRepository.arm] refused from a take's finalize until
  /// this cubit has delivered it (its DAW project written, Completed
  /// emitted), so no control can start a take the delivery would overwrite
  /// (#1638).
  PerformanceArmHold? _deliveryHold;

  void _releaseDeliveryHold() {
    _deliveryHold?.release();
    _deliveryHold = null;
  }

  /// Silently salvages any capture a crash left unfinalized (D-SALVAGE,
  /// #679): [PerformanceRepository.runBootRecovery] finalizes + renders each
  /// one in the background into the repository's `recovered/` area, where
  /// it stays until the user removes it — no prompt and
  /// no dialog-triggering state. The one thing surfaced is the honest busy
  /// fact: while there is actual salvage work, idle carries
  /// [PerformanceRecorderIdle.recovering], so the record button reads busy
  /// and a press is answered with why it did not arm (#1633). The
  /// composition root calls this unawaited
  /// at boot; [PerformanceRepository.arm]'s own gates (#671) cover the
  /// pedal for as long as the background finalize/render runs. Latched —
  /// safe to call once at boot.
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    // Probed first so a clean boot (the overwhelmingly common case) emits
    // nothing at all — the recovering flag only ever shows for real work.
    // The probe counts stranded bundles too, not just crashed captures: a
    // stranded-only boot re-runs a stem render that holds arm's gates just
    // as long (#679 r4).
    bool hasWork;
    try {
      hasWork = await _performance.hasBootRecoveryWork();
    } on Exception {
      hasWork = false; // unreadable root: runBootRecovery no-ops on it too
    }
    if (hasWork) _emit(const PerformanceRecorderIdle(recovering: true));
    try {
      await _performance.runBootRecovery();
    } finally {
      // In a finally so the flag can never wedge true past this call: if
      // recovery itself blew up (a genuine bug escaping its guards), a
      // permanently-disabled record button must not be the second casualty.
      _clearRecoveringWhenRenderSettles(_performance.unrecoveredTakes.length);
      _salvaging = false;
      _performance.makeListeningCopies();
      unawaited(_recoverDriveTakes());
    }
  }

  /// How long a drive that came back while the engine was busy waits before
  /// its takes are tried again.
  static const Duration _driveRetryInterval = Duration(seconds: 5);

  /// Finishes, without asking, the takes each drive attached now was being
  /// recorded to when it was pulled or the power was cut (SEG-58). The drive
  /// is held meanwhile, so it is not ejected under its own recovery. A drive
  /// mounted read-only is left alone.
  Future<void> _recoverDriveTakes() async {
    if (_storage == null || _salvaging || isClosed) return;
    // A drive that arrives meanwhile is looked at once this ends.
    _drivesChanged = true;
    if (_driveRecovery != null) return;
    _driveRetry?.cancel();
    var again = false;
    try {
      while (_drivesChanged && !_salvaging && !isClosed) {
        _drivesChanged = false;
        final pass = _recoverOnDrives(_storage);
        _driveRecovery = pass;
        again = await pass;
      }
    } finally {
      _driveRecovery = null;
    }
    if (again && !isClosed) {
      _driveRetry = Timer(
        _driveRetryInterval,
        () => unawaited(_recoverDriveTakes()),
      );
    }
  }

  /// One pass over the drives attached now; true when one was busy.
  ///
  /// A take cannot be recorded meanwhile, so the record button reads busy, as
  /// during [load]'s recovery.
  Future<bool> _recoverOnDrives(StorageRepository storage) async {
    var busy = false;
    var shown = false;
    try {
      for (final volume in storage.current) {
        final mountPoint = volume.mountPoint;
        if (volume.status != RemovableVolumeStatus.mounted ||
            mountPoint == null ||
            !await _performance.hasDriveTakes(volume.fingerprint)) {
          continue;
        }
        final HeldLease lease;
        try {
          lease = storage.acquire(
            StorageDestination.removable(volume.generation),
            WritePurpose.copy,
          );
        } on StorageFailure {
          busy = true;
          continue;
        }
        try {
          final current = state;
          final settled = switch (current) {
            PerformanceRecorderIdle(:final recovering) => !recovering,
            PerformanceRecorderCompleted() => true,
            _ => false,
          };
          if (settled && _performance.armBusy == null) {
            _emit(const PerformanceRecorderIdle(recovering: true));
            shown = true;
          }
          final done = await _performance.recoverDriveTakes(
            RecordingDrive(
              fingerprint: volume.fingerprint,
              label: volume.label,
              mountPoint: mountPoint,
            ),
          );
          if (!done) busy = true;
        } finally {
          lease.release();
        }
      }
    } on Object catch (error, stackTrace) {
      if (!isClosed) addError(error, stackTrace);
    }
    if (shown && !isClosed) {
      _clearRecoveringWhenRenderSettles(_performance.unrecoveredTakes.length);
    }
    return busy;
  }

  /// Salvages again the takes the last recovery could not recover, the
  /// player's Try again on the notice that says so (#1747). Recovery the app
  /// did not survive is never started by a start on its own; this is how
  /// such a take is tried again. Busy and settled as [load] is; a no-op
  /// unless idle with takes left unrecovered.
  Future<void> retryRecovery() async {
    final current = state;
    if (current is! PerformanceRecorderIdle ||
        current.recovering ||
        _performance.unrecoveredTakes.isEmpty) {
      return;
    }
    _emit(const PerformanceRecorderIdle(recovering: true));
    _salvaging = true;
    try {
      await _driveRecovery;
      await _performance.retryUnrecovered();
    } finally {
      _salvaging = false;
      unawaited(_recoverDriveTakes());
      _clearRecoveringWhenRenderSettles(_performance.unrecoveredTakes.length);
    }
  }

  /// Clears the [PerformanceRecorderIdle.recovering] flag this cubit's
  /// [load] set — but only once no render keeps
  /// [PerformanceRepository.armBusy] busy. A timed-out salvage render outlives
  /// `runBootRecovery` and keeps holding [PerformanceRepository.arm]'s
  /// render gate, so clearing the flag on return would make the button read
  /// ready while every press is refused. While the render is still live
  /// this polls at the same cadence as the post-disarm render poll, keeping
  /// the flag up until arming genuinely works again. Only ever clears a
  /// recovering idle (with or without a refused press on it) — anything else
  /// on screen is not this method's to stomp.
  ///
  /// The idle it settles on carries how many takes could not be recovered,
  /// so the player is told (#1198): a take left unrecovered silently would
  /// look lost.
  void _clearRecoveringWhenRenderSettles(int notRecovered) {
    // A refused press re-emits the recovering idle with its reason, so this
    // keys off the flag, not one exact state.
    bool recovering() =>
        state is PerformanceRecorderIdle &&
        (state as PerformanceRecorderIdle).recovering;
    final settled = PerformanceRecorderIdle(notRecovered: notRecovered);
    if (!recovering()) {
      if (notRecovered > 0 && state == const PerformanceRecorderIdle()) {
        _emit(settled);
      }
      return;
    }
    if (_performance.armBusy != PerformanceArmBusy.rendering) {
      _emit(settled);
      return;
    }
    _recoveringPoller?.cancel();
    _recoveringPoller = Timer.periodic(_renderPollInterval, (timer) {
      if (isClosed || !recovering()) {
        timer.cancel();
        return;
      }
      if (_performance.armBusy == PerformanceArmBusy.rendering) return;
      timer.cancel();
      _emit(settled);
    });
  }

  /// Arms or disarms depending on the current state; refused, with the
  /// reason, while a take finalizes, recovers or renders (no queue, #1633).
  /// That refusal is enforced authoritatively by [PerformanceRepository.arm]
  /// itself (#671) — that gate also covers the boot-time background salvage
  /// (which runs entirely inside the repository) — but refusing here
  /// first is not redundant: falling through to the arm branch would run the
  /// free-space probe and could emit a `lowDiskBlocked` idle state over the
  /// on-screen render progress or the recovering flag. A settled
  /// [PerformanceRecorderCompleted] (delivered or
  /// auto-discarded-short alike) arms a fresh capture exactly like
  /// [PerformanceRecorderIdle] does — [PerformanceRepository.arm] has no
  /// precondition beyond not already being armed, so there is no need to
  /// route back through an explicit idle state first. The double-press guard
  /// (a disarm within 1s of arming is ignored — the arm and disarm gestures
  /// are easy to fat-finger back to back on the same control) lives in
  /// [PerformanceRepository.disarm] itself (D-GUARD), rather than here.
  ///
  /// Every control toggles through here, the pedals and MIDI by way of the
  /// app (SEG-147). The answer tells them whether the press took, and
  /// whether this cubit's state already says why it did not. A press while an
  /// arm is under way joins it: a second arm would take the first one's lease
  /// on the drive.
  // ignore: prefer_void_public_cubit_methods
  Future<PerformanceToggleOutcome> toggleArm() async {
    const announced = (accepted: false, announced: true);
    if (_takeLocked()) return (accepted: false, announced: false);
    switch (state) {
      // Refused before the free-space probe, same reasoning as the
      // finalizing/rendering case. The salvage may be between its finalize
      // and its render: it is still recovering a take.
      case PerformanceRecorderIdle(recovering: true):
        _onArmRefused(
          PerformanceArmBusyRefusal(
            _performance.armBusy ?? PerformanceArmBusy.finalizing,
          ),
        );
        return announced;
      case PerformanceRecorderIdle():
      case PerformanceRecorderCompleted():
        return await (_arming ??= _arm().whenComplete(() => _arming = null));
      case PerformanceRecorderArmed():
        try {
          final result = await _performance.disarm();
          // A stop the engine refuses goes from Finalizing back to Armed,
          // which the stage reports (#1639).
          return (accepted: result.isOk, announced: !result.isOk);
        } on Object catch (error, stackTrace) {
          // The status stream settles the recorder (#1639); the error is
          // only logged here.
          addError(error, stackTrace);
          return announced;
        }
      // The repository names the work: a finalize, the render, or this
      // cubit's own delivery hold while the DAW project is written (#1638).
      case PerformanceRecorderFinalizing():
        _onArmRefused(
          PerformanceArmBusyRefusal(
            _performance.armBusy ?? PerformanceArmBusy.finalizing,
          ),
        );
        return announced;
      case PerformanceRecorderRendering():
        _onArmRefused(
          PerformanceArmBusyRefusal(
            _performance.armBusy ?? PerformanceArmBusy.rendering,
          ),
        );
        return announced;
    }
  }

  Future<PerformanceToggleOutcome>? _arming;

  Future<PerformanceToggleOutcome> _arm() async {
    const announced = (accepted: false, announced: true);
    // Busy work the repository would refuse anyway (a re-render, a
    // finalize this cubit did not start) is answered before a drive is
    // leased or measured, so the reason is never a low-disk one.
    final busy = _performance.armBusy;
    if (busy != null) {
      _onArmRefused(PerformanceArmBusyRefusal(busy));
      return announced;
    }
    final target = _armTarget();
    if (target == null) {
      _emit(
        PerformanceRecorderIdle(driveUnavailable: true, refusal: ++_refusals),
      );
      return announced;
    }
    if (await _volumeTooFullToArm(target.root)) {
      _releaseLease();
      _emit(
        PerformanceRecorderIdle(lowDiskBlocked: true, refusal: ++_refusals),
      );
      return announced;
    }
    // The lock can close while the space is measured: a power-off or a session
    // change must not find a take starting behind it.
    if (_takeLocked()) {
      _releaseLease();
      return (accepted: false, announced: false);
    }
    final EngineResult result;
    try {
      result = await _performance.arm(
        chains: _currentChains,
        names: _currentNames,
        root: target.root,
        scope: target.scope,
        drive: target.drive,
      );
    } on Object {
      if (_performance.armedDirectory != null) {
        // The take started and is recording on the drive; only a later
        // step failed (the arm snapshot could not be published). It keeps
        // its lease, so the drive cannot be ejected under it and a pull
        // still ends it as volumeLost; the armed state shows it.
        if (_lease?.isLost ?? false) {
          unawaited(_stopEarly(PerformanceStopReason.volumeLost));
        }
        return (accepted: true, announced: false);
      }
      // The bundle could not be created on the drive (full, read-only
      // on error, gone): give the drive back and say so, rather than
      // leave a lease that blocks eject and shutdown.
      _releaseLease();
      if (target.root == null) rethrow;
      _emit(
        PerformanceRecorderIdle(driveUnavailable: true, refusal: ++_refusals),
      );
      return announced;
    }
    if (_performance.armedDirectory == null) {
      // Refused (a guard, a render in flight) or failed: no take holds
      // the drive.
      _releaseLease();
    } else if (_lease?.isLost ?? false) {
      // The drive went during the arm's own awaits.
      unawaited(_stopEarly(PerformanceStopReason.volumeLost));
    }
    // A refusal by the repository is published with its reason
    // ([PerformanceRepository.armRefusals]); one by the engine is not.
    return (accepted: result.isOk, announced: result == EngineResult.notReady);
  }

  /// Ends the take in [dir] and completes once it is whole on its drive, for
  /// a restart or a shutdown (SEG-275); at once when [dir] is null or its take
  /// was discarded as too short. Unlike [toggleArm] it has no double-press
  /// guard, and a short take is kept too. A take that is already ending is
  /// waited for, and one that another was recorded after is only looked at: the
  /// other is left alone. Throws when the take could not be stopped or saved,
  /// with every file of it kept; calling it again then tries again. Its stems
  /// may still be rendering: [takeDelivered].
  Future<void> finishTake(String? dir) {
    if (dir == null || dir == _discardedDir) return Future.value();
    final end = _ends[dir] ??= _TakeEnd(
      lease: dir == _takeDir ? _takeLease : null,
      id: _takeId(dir),
    );
    return end.running ??= _finish(
      dir,
      end,
    ).then((_) => _ends.remove(dir)).whenComplete(() => end.running = null);
  }

  /// What tells the take in [dir] from another one in the same folder.
  Object? _takeId(String dir) =>
      _performance.readManifest(dir)?.native['take_id'];

  Future<void> _finish(String dir, _TakeEnd end) async {
    final taken = end.lease;
    final isLast = dir == _takeDir;
    if (isLast) _keepTake = true;
    // The take's own lease ends with its finalize, before the take is
    // confirmed: this one keeps the drive from being ejected until then, and
    // tells when it goes.
    HeldLease? held;
    bool driveLost() => (taken?.isLost ?? false) || (held?.isLost ?? false);
    bool moved() {
      if (!Directory(dir).existsSync()) return true;
      final id = _takeId(dir);
      return id != null && end.id != null && id != end.id;
    }

    try {
      if (taken != null && !driveLost()) {
        held = _storage!.acquire(taken.target, WritePurpose.recording);
      }
      if (_performance.armedDirectory == dir) {
        final result = await _performance.disarmAndFinalize();
        if (!result.isOk) throw PerformanceTakeNotSaved(dir);
      } else if (moved()) {
        throw PerformanceTakeNotSaved(dir, moved: true);
      } else if (isLast &&
          !(_performance.readManifest(dir)?.finalized ?? false)) {
        // An earlier try stopped the engine but could not finalize the take.
        if (driveLost()) throw PerformanceTakeNotSaved(dir);
        // Delivered from the capture status, as after a stop.
        _captureDir = dir;
        await _performance.finalizeStopped(dir);
      }
      // Its files may say it only once it is finalized.
      end.id ??= _takeId(dir);
      await _performance.confirmTake(dir);
      // Whatever still reads there, it is not on the drive that went.
      if (driveLost()) throw PerformanceTakeNotSaved(dir);
    } on Object catch (error, stackTrace) {
      if (held != null && !driveLost()) {
        await _lostSoon(held);
      }
      final lost = error is StorageVolumeLost || driveLost();
      if (!lost && !moved()) rethrow;
      Error.throwWithStackTrace(
        PerformanceTakeNotSaved(dir, driveLost: lost, moved: !lost),
        stackTrace,
      );
    } finally {
      held?.release();
    }
  }

  /// Waits for the drive [lease] holds to be reported gone, which happens a
  /// moment after its writes start to fail, or for long enough to know that it
  /// is still there.
  static Future<void> _lostSoon(HeldLease lease) => Future.any([
    lease.lost,
    Future<void>.delayed(const Duration(seconds: 2)),
  ]);

  /// Completes once the take [finishTake] ended has its stems and its DAW
  /// project, or none are coming: a start finishes neither for a take that
  /// was saved, only the Library does, when asked for its DAW project.
  /// [onProgress] is told the render's percent. A render that stands still
  /// for the stall limit is not waited for: the take is safe without it.
  Future<void> takeDelivered({void Function(int percent)? onProgress}) async {
    var percent = -1;
    var still = Duration.zero;
    while (!isClosed) {
      final progress = _performance.renderProgress;
      if (_deliveryHold == null && progress.done) return;
      if (progress.progressPercent != percent) {
        percent = progress.progressPercent;
        still = Duration.zero;
        onProgress?.call(percent);
      } else if (still >= _renderStallLimit) {
        return;
      }
      await Future<void>.delayed(_renderPollInterval);
      still += _renderPollInterval;
    }
  }

  /// Where this arm records, resolved from [_destination]: Internal, or a
  /// mounted USB drive under a `recording` lease. Null when the chosen drive
  /// cannot take a recording now (the lease is refused).
  ({String? root, GuardScope scope, RecordingDrive? drive})? _armTarget() {
    // A lease no take holds any more never outlives the next arm.
    _releaseLease();
    final destination = _destination();
    final storage = _storage;
    if (storage == null || destination is! RemovableDestination) {
      return (root: null, scope: const GuardScope.internal(), drive: null);
    }
    final generation = destination.generation;
    final volume = storage.current
        .where((v) => v.generation == generation)
        .firstOrNull;
    final mountPoint = volume?.mountPoint;
    if (volume == null || mountPoint == null) return null;
    final HeldLease lease;
    try {
      lease = storage.acquire(destination, WritePurpose.recording);
    } on StorageFailure {
      return null;
    }
    _releaseLease();
    _lease = lease;
    _leaseLabel = volume.label;
    unawaited(lease.lost.then((_) => _onLeaseLost(lease)));
    return (
      root: '$mountPoint/$usbPerformancesDirectory',
      scope: GuardScope.removable(generation),
      drive: RecordingDrive(
        fingerprint: volume.fingerprint,
        label: volume.label,
        mountPoint: mountPoint,
      ),
    );
  }

  /// The drive under a take went: end the take at what it has.
  void _onLeaseLost(HeldLease lease) {
    if (lease != _lease || isClosed) return;
    if (_performance.armedDirectory == null) return;
    unawaited(_stopEarly(PerformanceStopReason.volumeLost));
  }

  void _releaseLease() {
    _lease?.release();
    _lease = null;
    _leaseLabel = null;
  }

  /// A refused arm: say why on the state the press found, so the refusal is
  /// visible rather than a dead control (#1633). Idle keeps its
  /// recovering flag; a finishing take keeps its face and counts the press.
  void _onArmRefused(PerformanceArmRefusal refusal) {
    final current = state;
    switch (current) {
      case PerformanceRecorderIdle():
      case PerformanceRecorderCompleted():
        _emit(
          PerformanceRecorderIdle(
            recovering:
                current is PerformanceRecorderIdle && current.recovering,
            refusedBy: switch (refusal) {
              PerformanceArmGuardRefusal(:final refusal) =>
                refusal.blockers.first.kind,
              PerformanceArmBusyRefusal() => null,
            },
            busyWith: switch (refusal) {
              PerformanceArmBusyRefusal(:final busy) => busy,
              PerformanceArmGuardRefusal() => null,
            },
            refusal: ++_refusals,
          ),
        );
      case PerformanceRecorderFinalizing(
        :final elapsed,
        :final endedBySessionChange,
      ):
        _emit(
          PerformanceRecorderFinalizing(
            refusal: ++_refusals,
            refusedWith: refusal,
            elapsed: elapsed,
            endedBySessionChange: endedBySessionChange,
          ),
        );
      case PerformanceRecorderRendering(
        :final percent,
        :final name,
        :final stoppedOnItsOwn,
        :final endedBySessionChange,
      ):
        _emit(
          PerformanceRecorderRendering(
            percent: percent,
            name: name,
            refusal: ++_refusals,
            refusedWith: refusal,
            stoppedOnItsOwn: stoppedOnItsOwn,
            endedBySessionChange: endedBySessionChange,
          ),
        );
      case PerformanceRecorderArmed():
        break;
    }
  }

  void _onStatus(PerformanceCaptureStatus status) {
    _statuses++;
    switch (status) {
      case PerformanceCaptureStatus.idle:
        // The initial replay, or a take that could not be finalized: no
        // delivery follows, the repository is free to record again, and the
        // take stays on disk (#1638, #1639, SEG-289).
        if (state is PerformanceRecorderFinalizing) {
          unawaited(_failUnsavedTake());
        } else {
          _releaseDeliveryHold();
        }
      case PerformanceCaptureStatus.armed
          when state is PerformanceRecorderFinalizing &&
              _captureDir != null &&
              _performance.armedDirectory == _captureDir:
        // The stop failed before the engine stopped: no delivery follows.
        _releaseDeliveryHold();
        _resumeAfterFailedStop();
      case PerformanceCaptureStatus.armed:
        // A disarm the engine refused leaves the take armed: no delivery.
        _releaseDeliveryHold();
        _captureDir = _performance.armedDirectory;
        _takeDir = _captureDir;
        if (_discardedDir == _takeDir) _discardedDir = null;
        _takeLease = _lease;
        _ends.remove(_takeDir);
        _keepTake = false;
        _armedAt = _now();
        _sawOverrun = false;
        _lowDiskAtArm = false;
        _ticksSinceDiskCheck = 0;
        _finishingSelfStop = false;
        // Cleared on arm, not only in _finishRender: the short-empty path in
        // _afterFinalized emits `discardedShort` and returns before ever
        // reaching that reset, so a disk-stop on a capture too short to keep
        // would leave the reason set and the NEXT capture would report itself
        // as stopped-for-disk on a perfectly healthy volume.
        _stopReason = null;
        _armedTicker?.cancel();
        _emitArmedTick();
        _armedTicker = Timer.periodic(
          _armedTickInterval,
          (_) => _emitArmedTick(),
        );
        unawaited(_checkLowDisk(_captureDir));
      case PerformanceCaptureStatus.finalizing:
        _armedTicker?.cancel();
        _armedTicker = null;
        _deliveryHold ??= _performance.holdArm();
        _endedBySessionChange = _performance.endedBySessionChange;
        _emit(
          PerformanceRecorderFinalizing(
            refusal: _refusals,
            elapsed: switch (state) {
              PerformanceRecorderArmed(:final elapsed) ||
              PerformanceRecorderFinalizing(:final elapsed) => elapsed,
              _ => Duration.zero,
            },
            endedBySessionChange: _endedBySessionChange,
          ),
        );
      case PerformanceCaptureStatus.done:
        // One last read, and the only one that can see the whole capture.
        // The armed ticker stopped at `finalizing`, but the drain thread's
        // FINAL cycle — the one disarm joins, which flushes everything still
        // buffered — runs after that, so it can silence-fill frames no armed
        // tick ever sampled. `done` is emitted strictly after that join, and
        // the counters survive disarm (they reset on the next arm), so this
        // reads the complete total. Without it a glitch in the closing
        // quarter-second finalized as a clean take (#710).
        if (_performance.captureProgress.overrun) _sawOverrun = true;
        // The take is finalized: the drive is free to eject.
        _releaseLease();
        unawaited(_afterFinalized());
    }
  }

  void _emitArmedTick() {
    // Re-sample the volume periodically. The old behaviour checked once at arm
    // and carried that answer for the whole session, which is how a capture
    // that armed onto a healthy disk ran 13.5 hours and filled 110GB unnoticed
    // (#640) — the disk was fine at arm, and nothing ever looked again.
    if (++_ticksSinceDiskCheck >= _diskCheckEveryTicks) {
      _ticksSinceDiskCheck = 0;
      unawaited(_checkLowDisk(_captureDir));
    }
    final progress = _performance.captureProgress;
    // The engine stopped the take on its own: the destination reached its
    // reserve, the storage fell behind, or a write failed (a quota, a
    // read-only remount, an I/O error). Until this was published the thread
    // died silently and the capture stayed "armed" forever with its handles
    // open (#652).
    if (progress.selfStopped) {
      unawaited(_finishSelfStopped(progress.stopReason));
      return;
    }
    // Latched, not just displayed: the overrun counter lives on the live
    // snapshot, which is gone by the time the capture completes — the
    // completion dialog's glitch banner needs the fact carried across.
    if (progress.overrun) _sawOverrun = true;
    _emit(
      PerformanceRecorderArmed(
        elapsed: progress.elapsed,
        overrun: progress.overrun,
        lowDiskWarning: _lowDiskAtArm,
        volumeLabel: _leaseLabel,
      ),
    );
  }

  /// Whether the export volume is already too full to start a capture: it
  /// cannot hold [PerformanceRepository.minimumTake] above its reserve (a
  /// USB drive keeps none), so the take would stop as soon as it started.
  /// An unanswerable volume (`null`) arms as before — this gate only ever
  /// acts on a number it actually has.
  Future<bool> _volumeTooFullToArm(String? target) async {
    final String root;
    try {
      // A USB take's directory may not exist yet: its drive's mount point is
      // the volume measured.
      root = target == null
          ? await _performance.exportsRoot()
          : _mountOf(target);
    } on Object {
      return false; // cannot resolve the root: not this gate's call to block
    }
    final free = await _freeSpaceBytes(root);
    return free != null &&
        free < _performance.minimumFreeBytesToArmAt(root: target);
  }

  Future<void> _checkLowDisk(String? dir) async {
    if (dir == null) return;
    final free = await _freeSpaceBytes(dir);
    // A platform that cannot answer must not be read as "no space".
    if (free == null) return;
    // A take on a USB drive holds its lease, and keeps no reserve there.
    final minimum = _performance.minimumFreeBytesToArmAt(
      root: _lease == null ? null : dir,
    );
    _lowDiskAtArm = free < minimum + lowDiskThresholdBytes;
    if (state is PerformanceRecorderArmed) _emitArmedTick();
  }

  /// Finalizes a take the engine stopped on its own, so it is a playable
  /// bundle, and remembers why ([reason], from the engine, which records it
  /// before it publishes the stop).
  ///
  /// Goes through [PerformanceRepository.disarmAndFinalize], not
  /// [PerformanceRepository.disarm]: this is not the operator's toggle
  /// gesture, so it must not be swallowed by the double-press guard that path
  /// applies.
  ///
  /// A second trigger shares it: the USB drive under the take going away
  /// ([PerformanceStopReason.volumeLost]). Whichever comes first wins; the
  /// pulled drive also fails the engine's next write, and that second stop
  /// is the one this guard swallows.
  Future<void> _finishSelfStopped(PerfStopReason reason) =>
      _stopEarly(switch (reason) {
        PerfStopReason.reserveReached => PerformanceStopReason.reserveReached,
        PerfStopReason.slowStorage => PerformanceStopReason.slowStorage,
        PerfStopReason.deviceChanged => PerformanceStopReason.deviceChanged,
        PerfStopReason.writeFailed => PerformanceStopReason.diskFull,
        PerfStopReason.idle => PerformanceStopReason.idle,
        PerfStopReason.lengthLimit => PerformanceStopReason.lengthLimit,
        // No reason published: the sidecar's `stopped_early` decides.
        PerfStopReason.none || PerfStopReason.disarm => null,
      });

  /// Ends the take at what it has, remembering [reason] (null leaves it to
  /// the sidecar's `stopped_early`).
  Future<void> _stopEarly(PerformanceStopReason? reason) async {
    if (_finishingSelfStop) return; // a slow finalize must not re-enter
    _finishingSelfStop = true;
    _armedTicker?.cancel();
    _armedTicker = null;
    _stopReason = reason;
    try {
      await _performance.disarmAndFinalize();
    } on Object catch (error, stackTrace) {
      // Settled through the status stream, as in [toggleArm] (#1639).
      addError(error, stackTrace);
    }
  }

  /// The mount point a USB take's root is under.
  static String _mountOf(String root) =>
      root.substring(0, root.length - usbPerformancesDirectory.length - 1);

  /// A stop that failed before the engine stopped (the lane export or the
  /// engine's disarm threw or was refused): the same take goes on. Its
  /// face comes back with everything this cubit knows about it kept (when
  /// it started, why it is stopping, its glitch flag), and the move from
  /// Finalizing back to Armed is what the UI says "could not be stopped"
  /// for (#1639). A self-stopped take is not retried from here: its
  /// [_finishingSelfStop] stays set, and the next press tries again.
  void _resumeAfterFailedStop() {
    final progress = _performance.captureProgress;
    _emit(
      PerformanceRecorderArmed(
        elapsed: progress.elapsed,
        overrun: progress.overrun,
        lowDiskWarning: _lowDiskAtArm,
        volumeLabel: _leaseLabel,
      ),
    );
    _armedTicker?.cancel();
    _armedTicker = Timer.periodic(_armedTickInterval, (_) => _emitArmedTick());
  }

  /// Fails a take that could not be finalized, as [_failTake] does, and tells
  /// one whose drive went from one that could not be saved. Until that is
  /// known the take is still ending: it keeps its lease and its delivery hold,
  /// and nothing else can be recorded.
  Future<void> _failUnsavedTake() async {
    final seen = _statuses;
    final lease = _lease;
    if (lease != null &&
        !lease.isLost &&
        _stopReason != PerformanceStopReason.volumeLost) {
      await _lostSoon(lease);
      // Closed, or the take is being saved again: that try settles it.
      if (isClosed || seen != _statuses) return;
    }
    _failTake(
      _stopReason == PerformanceStopReason.volumeLost ||
              (lease?.isLost ?? false)
          ? PerformanceTakeFailure.driveLost
          : PerformanceTakeFailure.notSaved,
    );
  }

  /// Ends a take that could not be finalized or delivered on an idle that
  /// says so, so the recorder never stays on saving or rendering and
  /// Capture is available again (#1639).
  void _failTake(PerformanceTakeFailure failure) {
    _armedTicker?.cancel();
    _armedTicker = null;
    _renderPoller?.cancel();
    _captureDir = null;
    _armedAt = null;
    _stopReason = null;
    _finishingSelfStop = false;
    _releaseLease();
    // No delivery follows: Capture is available from the moment this shows
    // (#1638).
    _releaseDeliveryHold();
    _emit(PerformanceRecorderIdle(takeFailed: failure));
  }

  /// Delivers a finalized take; anything it throws ends the take as not
  /// finished rather than leaving the recorder on its rendering face. The
  /// delivery hold is released as the take is delivered or fails, and in
  /// any case when this ends.
  Future<void> _afterFinalized() async {
    try {
      await _deliver();
    } on Object catch (error, stackTrace) {
      addError(error, stackTrace);
      if (state is! PerformanceRecorderCompleted) {
        _failTake(PerformanceTakeFailure.notFinished);
      }
    } finally {
      _releaseDeliveryHold();
    }
  }

  Future<void> _deliver() async {
    final dir = _captureDir;
    final armedAt = _armedAt;
    _armedAt = null;
    if (dir == null) return;
    final elapsed = armedAt == null
        ? Duration.zero
        : _now().difference(armedAt);
    // Null rather than zero when there was no armed-at to measure from (a
    // recovered boot capture): the dialog drops the figure instead of
    // printing 0:00 for a take that plainly ran longer.
    _completedDuration = armedAt == null ? null : elapsed;
    if (!_keepTake && _isShortEmptyCapture(dir, elapsed)) {
      // The offline render already started in the background (disarm's own
      // fire-and-forget); the discard cancels it, so the render slot is free
      // for the next take (#1638).
      _discardedDir = dir;
      await _performance.discardUnfinalized(dir);
      _captureDir = null;
      _releaseDeliveryHold();
      _emit(const PerformanceRecorderCompleted.discardedShort());
      return;
    }
    await _runRenderPipeline(dir);
  }

  bool _isShortEmptyCapture(String dir, Duration elapsed) {
    if (elapsed >= const Duration(seconds: 2)) return false;
    return !_performance.captureHasEvents(dir);
  }

  Future<void> _runRenderPipeline(String dir) async {
    _emit(
      PerformanceRecorderRendering(
        percent: 0,
        name: _basename(dir),
        refusal: _refusals,
        stoppedOnItsOwn: _stoppedOnItsOwn,
        endedBySessionChange: _endedBySessionChange,
      ),
    );
    final completer = Completer<void>();
    _renderPoller?.cancel();
    _renderPoller = Timer.periodic(_renderPollInterval, (_) {
      _pollRender(dir, completer);
    });
    _pollRender(dir, completer);
    return await completer.future;
  }

  void _pollRender(String dir, Completer<void> completer) {
    if (completer.isCompleted) return;
    try {
      _pollRenderOnce(dir, completer);
    } on Object catch (error, stackTrace) {
      // Ends the delivery as not finished rather than polling forever.
      _renderPoller?.cancel();
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    }
  }

  void _pollRenderOnce(String dir, Completer<void> completer) {
    final progress = _performance.renderProgress;
    final current = state;
    _emit(
      PerformanceRecorderRendering(
        percent: progress.progressPercent,
        name: _basename(dir),
        refusal: _refusals,
        // A tick keeps the last refused press's reason.
        refusedWith: current is PerformanceRecorderRendering
            ? current.refusedWith
            : null,
        stoppedOnItsOwn: _stoppedOnItsOwn,
        endedBySessionChange: _endedBySessionChange,
      ),
    );
    if (!progress.done) return;
    _renderPoller?.cancel();
    unawaited(
      _finishRender(
        dir,
        renderFailed: progress.failed,
      ).then(completer.complete, onError: completer.completeError),
    );
  }

  /// [renderFailed]: the worker could not use the manifest at all, so there
  /// are no track results to inspect; the captured bundle and master stay.
  Future<void> _finishRender(String dir, {bool renderFailed = false}) async {
    // A full volume must not take the capture down with it. Observed on the
    // appliance: `writeFrom failed ... No space left on device` escaped the
    // DAW project write, and because it is awaited on this method's FIRST
    // line the `PerformanceRecorderCompleted` emit on its last never ran —
    // the console sat in `Rendering` forever and never reported that the
    // capture had stopped at all (#640).
    //
    // The take is already safe by this point: finalize wrote the WAVs and the
    // manifest before the render started. The DAW project is the only
    // casualty, and Library > Audio's `DAW project` writes it again from the
    // finished bundle — which is why the catch lives here and not inside
    // `writeDawProject`, whose throwing is how the Library reports it.
    List<DawTrack> tracks;
    try {
      tracks = await _performance.writeDawProject(dir);
    } on Object {
      // Any failure, not only a full disk: a malformed manifest throws a
      // cast error, and the take must still complete (#1639).
      tracks = const [];
    }
    _captureDir = null;
    final anyFailed =
        renderFailed ||
        _performance.renderTrackStatuses.any((s) => !s.succeeded);
    final manifest = _performance.readManifest(dir);
    final stoppedEarly = _stopReason ?? _stopReasonOf(manifest);
    _stopReason = null;
    // Belt to the `done`-time snapshot read's braces (#710). The engine's
    // counters are live state: a device change reconfigures the engine on the
    // way to finalize, and any future teardown ordering could do the same.
    // The sidecar is the durable record of what the drain actually wrote, so
    // a take whose silence only survives there still finalizes honestly.
    if ((manifest?.zeroFilledFrames ?? 0) > 0) _sawOverrun = true;
    // A take that stopped on its own (#1767) did not fail; a stem that did
    // is the news.
    final onItsOwn =
        stoppedEarly == PerformanceStopReason.idle ||
        stoppedEarly == PerformanceStopReason.lengthLimit;
    final PerformanceRecordResult result;
    if (stoppedEarly != null && !(onItsOwn && anyFailed)) {
      result = PerformanceRecordStoppedEarly(dir, stoppedEarly);
    } else if (anyFailed) {
      result = PerformanceRecordPartial(dir);
    } else {
      result = PerformanceRecordDone(dir);
    }
    // Delivered: Capture is available from the moment Completed shows.
    _releaseDeliveryHold();
    _emit(
      PerformanceRecorderCompleted(
        result,
        tracks: tracks,
        duration: _completedDuration,
        hadGlitch: _sawOverrun,
        endedBySessionChange: _endedBySessionChange,
      ),
    );
  }

  PerformanceStopReason? _stopReasonOf(PerformanceManifest? manifest) =>
      switch (manifest?.stoppedEarly) {
        'disk_full' => PerformanceStopReason.diskFull,
        'device_changed' => PerformanceStopReason.deviceChanged,
        'reserve_reached' => PerformanceStopReason.reserveReached,
        'slow_storage' => PerformanceStopReason.slowStorage,
        'idle' => PerformanceStopReason.idle,
        'length_limit' => PerformanceStopReason.lengthLimit,
        _ => null,
      };

  void _emit(PerformanceRecorderState next) {
    if (isClosed) return;
    emit(next);
  }

  @override
  Future<void> close() {
    _releaseLease();
    _releaseDeliveryHold();
    _armedTicker?.cancel();
    _renderPoller?.cancel();
    _recoveringPoller?.cancel();
    _driveRetry?.cancel();
    unawaited(_volumesSubscription?.cancel());
    unawaited(_statusSubscription.cancel());
    unawaited(_refusalSubscription.cancel());
    return super.close();
  }
}

/// The end of one take, from the first [PerformanceRecorderCubit.finishTake]
/// for it until it is saved.
class _TakeEnd({
  /// The lease the take held on its USB drive while it was recorded.
  required final HeldLease? lease,

  /// The take's id, when its files say one.
  required var Object? id,
}) {
  /// The try in flight: a second call shares it, so one that takes long is not
  /// started twice.
  Future<void>? running;
}
