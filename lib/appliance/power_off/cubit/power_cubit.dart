import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:clock/clock.dart';
import 'package:equatable/equatable.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/appliance/power_off/power_step.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:update_repository/update_repository.dart';

export 'package:segno/appliance/power_off/power_step.dart';

part 'power_state.dart';

/// Drives Power options → save → Safe to switch off / Restarting for the
/// rear power button, Settings' Power row and the update's Install and
/// restart.
///
/// Restart and Shut down share one guarded path: refused while a take, an
/// update install or a transfer is in flight; otherwise stop the transport,
/// flush settings, save the session, hold [GuardKind.restart], wait for
/// storage leases, ask the installer again, then reboot or halt. The save
/// reports each of those stages as [PowerState.step], so the Saving face can
/// tick them off. A failed save keeps Segno on (Stay on / Retry), as does a
/// reset that fails after it ([PowerPhase.resetFailed]). An unnamed session is
/// saved under the next automatic name; one with nothing to lose
/// ([PowerSnapshot.sessionHasContent] false) skips only the session write.
///
/// A performance being recorded does not refuse (SEG-275): the commit asks
/// first ([PowerPhase.confirmRecording]), then finishes the recording and has
/// it whole on its drive before anything else stops. A recording that cannot
/// be finished keeps Segno on with nothing else touched. One that had stopped
/// by itself before the answer is told of first
/// ([PowerPhase.recordingStopped]).
///
/// Shut down without saving skips only the session write too, after asking
/// once more ([PowerPhase.confirmDiscard]). A restart always saves.
///
/// The press only sees the app's record of an update. RAUC's own state can
/// outlive it (#1498), so it is asked again once the save has landed, before
/// the goodbye face: an install there refuses with the update refusal
/// instead of showing Restarting or Safe to switch off. The helper asks it
/// once more at the reset itself, and its refusal reads the same way.
///
/// Never calls another cubit. A transfer in flight and the storage settle
/// are read from the [StorageRepository]; every other step is an injected
/// closure, and the save is handed in at each commit by the host that owns
/// the session.
/// Take-start is suppressed via [PowerState.isUiUp] — ControlCubit reads
/// that flag; there is no shared latch.
class PowerCubit({
  required final void Function() _stopTransport,
  required final FutureOr<void> Function({required bool retry}) _flush,
  required final StorageRepository _storage,
  required final LogSink _log,
  required final GuardRegistry _guards,
  required final void Function() _pedalGoodbye,
  required final void Function() _pedalResume,
  required final Future<void> Function() _powerOff,
  required final Future<void> Function() _reboot,
  required final Future<bool> Function() _updateInstalling,
  final Duration _markHold = const Duration(seconds: 2),
}) extends Cubit<PowerState> {
  /// Creates a [PowerCubit].
  this : super(const PowerState());

  /// The save of the commit in progress, kept for Retry.
  Future<void> Function()? _save;

  /// The name [_save] writes the session under; null when it writes nothing.
  String? _session;

  /// Finishes the performance being recorded, for a commit that chose to;
  /// kept for Retry.
  PowerRecording? _recording;

  /// Whether [_recording] is finished and whole on its drive: a Retry then
  /// goes on to the session, which is what failed.
  bool _recordingSaved = false;

  /// The recordings that were still being saved after [recordingLimit], by
  /// folder: the next commit waits for each again, so its end is never left
  /// unsaid.
  final Map<String, _SlowSave> _slow = {};

  OperationGuard? _guard;

  /// When Power options last opened, or the panel last turned into another
  /// with a button that switches off in the place of one that did not.
  DateTime? _turnedAt;

  /// Whether the question asks again after a failed save.
  bool _retrying = false;

  /// Marks the save in progress as slow once [slowSave] has passed.
  Timer? _slowTimer;

  /// How long a halt waits for storage writes and ejects to finish.
  static const Duration storageSettleLimit = Duration(seconds: 30);

  /// How long the recording has to be stopped and whole on its drive, so a
  /// drive that hangs cannot hold the Saving face forever. Segno then stays
  /// on, and Retry waits for the same save.
  static const Duration recordingLimit = Duration(minutes: 2);

  /// How long the save runs before the Saving face shows (owner, #1553). A
  /// faster save goes straight to the goodbye; the largest session measured
  /// on the console writes in about 250 ms.
  static const Duration slowSave = Duration(milliseconds: 500);

  /// How long the panel ignores its commits after Power options opened, or
  /// it turned into the question. A tap already on its way, or the second of
  /// two, must not switch Segno off.
  static const Duration turnedHold = Duration(milliseconds: 700);

  /// A short press of `KEY_POWER`, or Settings' Power row. Opens Power
  /// options, or the refusal while a take, an update install or a transfer
  /// is in flight, or the one question of a shutdown while a performance is
  /// recorded. No-op while any power UI is up.
  void press(PowerSnapshot snapshot) {
    if (state.isUiUp) return;
    if (_refused(snapshot, asks: true)) return;
    if (snapshot.recording) {
      _askRecording(PowerAction.shutDown);
      return;
    }
    _turnedAt = clock.now();
    _set(PowerPhase.options);
  }

  /// The panel shows Power options, which can be a while after the [press]:
  /// the moment it ignores its commits for starts here.
  void optionsShown() {
    if (state.phase == PowerPhase.options) _turnedAt = clock.now();
  }

  /// The update install ended. The refusal that was waiting for it turns
  /// into Power options, or into whatever else [snapshot] refuses on.
  void updateEnded(PowerSnapshot snapshot) {
    if (state.refusal != PowerRefusal.update) return;
    if (_refused(snapshot, asks: true)) return;
    if (snapshot.recording) {
      _askRecording(PowerAction.shutDown);
      return;
    }
    _turnedAt = clock.now();
    _set(PowerPhase.options);
  }

  /// Cancel, Keep playing, Keep recording or Stay on: drops the power UI.
  /// No-op once the save is under way.
  void dismiss() {
    if (!state.isDismissible) return;
    _releaseReset();
    _turnedAt = null;
    _forget();
    _set(PowerPhase.idle);
  }

  /// Saves, then reboots. From Power options, or straight from an update's
  /// Install and restart (which has asked already). An empty unnamed
  /// session reboots without a save.
  void restart(
    PowerSnapshot snapshot, {
    required Future<void> Function() save,
  }) => _commit(PowerAction.restart, snapshot, save);

  /// Saves, then halts. From Power options. An empty unnamed session halts
  /// without a save.
  void shutDown(
    PowerSnapshot snapshot, {
    required Future<void> Function() save,
  }) => _commit(PowerAction.shutDown, snapshot, save);

  void _askRecording(PowerAction action) {
    // An update that ends opens this by itself, and its answer stands where
    // other buttons did.
    _turnedAt = clock.now();
    emit(PowerState(phase: PowerPhase.confirmRecording, action: action));
  }

  /// Save and shut down, or Save and restart, while a performance is
  /// recorded: finishes [recording], then goes on as [shutDown] and [restart]
  /// do. A recording that ended by itself since the question is waited for,
  /// has to be whole on its drive all the same, and is told of
  /// ([PowerPhase.recordingStopped]) before anything else stops.
  void saveRecording(
    PowerSnapshot snapshot, {
    required Future<void> Function() save,
    required PowerRecording recording,
  }) {
    if (state.phase != PowerPhase.confirmRecording || _justTurned) return;
    _turnedAt = null;
    final action = state.action!;
    if (_refused(snapshot, asks: true, finishes: true)) return;
    _recording = recording;
    _decide(snapshot, save);
    unawaited(_run(action, retry: false));
  }

  /// Shut down, or Restart, under the word that the recording had stopped by
  /// itself: goes on with what was chosen before it.
  void goOn(PowerSnapshot snapshot, {required Future<void> Function() save}) {
    if (state.phase != PowerPhase.recordingStopped || _justTurned) return;
    _turnedAt = null;
    final action = state.action!;
    if (_refused(snapshot, finishes: true)) return;
    if (_save != _discard) _decide(snapshot, save);
    unawaited(_run(action, retry: _retrying));
  }

  /// Shut down without saving, on Power options: asks once more.
  void askToDiscard() {
    if (state.phase != PowerPhase.options || _justTurned) return;
    _askAgain(retry: false);
  }

  void _askAgain({required bool retry}) {
    _turnedAt = clock.now();
    _retrying = retry;
    _set(PowerPhase.confirmDiscard);
  }

  /// Go back: from the question to Power options.
  void keepSession() {
    if (state.phase != PowerPhase.confirmDiscard) return;
    _turnedAt = null;
    _forget();
    _set(PowerPhase.options);
  }

  /// The answer to [askToDiscard]: halts without writing the session. The
  /// settings are still flushed and the storage still settles; nothing saved
  /// before is touched.
  void shutDownWithoutSaving(PowerSnapshot snapshot) {
    if (state.phase != PowerPhase.confirmDiscard || _justTurned) return;
    _turnedAt = null;
    if (_refused(
      snapshot,
      asks: _stillFinishes(snapshot),
      finishes: _recording != null,
    )) {
      return;
    }
    _recording ??= _slow.values.firstOrNull?.recording;
    _log.info('power: shut down without saving the session');
    _session = null;
    _save = _discard;
    unawaited(_run(PowerAction.shutDown, retry: _retrying));
  }

  bool get _justTurned => switch (_turnedAt) {
    // The console sets its clock from the network after a start: a clock set
    // back must not leave the buttons dead.
    final at? => switch (clock.now().difference(at)) {
      final passed => !passed.isNegative && passed < turnedHold,
    },
    null => false,
  };

  /// Retry after a failed save: the same steps, with the settings flush in
  /// its repairing mode. A commit that chose to write nothing decides again
  /// from [snapshot], so a session that gained content or a name since then
  /// is saved. A session write already chosen is kept.
  ///
  /// A shutdown without saving asks again: the failure says that nothing was
  /// lost, and Retry must not lose it unasked.
  ///
  /// After a failed reset, only the reset runs again: the session is on disk
  /// and the restart guard has let nothing change since.
  void retry(PowerSnapshot snapshot, {required Future<void> Function() save}) {
    if (state.phase == PowerPhase.resetFailed) {
      if (_refused(snapshot)) return;
      unawaited(_retryReset());
      return;
    }
    if (state.phase != PowerPhase.saveFailed || _save == null) return;
    if (!state.failure.canRetry) return;
    if (_refused(
      snapshot,
      asks: _stillFinishes(snapshot),
      finishes: _recording != null,
    )) {
      return;
    }
    final action = state.action!;
    if (_save == _discard && snapshot.unsaved) {
      _askAgain(retry: true);
      return;
    }
    if (_save == _nothingToSave || _save == _discard) _decide(snapshot, save);
    unawaited(_run(action, retry: true));
  }

  /// Whether the commit has yet to finish the performance [snapshot] is about,
  /// so one being recorded does not refuse.
  bool _stillFinishes(PowerSnapshot snapshot) =>
      !_recordingSaved &&
      _recording != null &&
      _recording!.take == snapshot.take;

  void _commit(
    PowerAction action,
    PowerSnapshot snapshot,
    Future<void> Function() save,
  ) {
    if (state.phase != PowerPhase.idle && state.phase != PowerPhase.options) {
      return;
    }
    if (_justTurned) return;
    _turnedAt = null;
    if (_refused(snapshot, asks: true)) return;
    if (snapshot.recording) {
      _askRecording(action);
      return;
    }
    _recording = _slow.values.firstOrNull?.recording;
    _decide(snapshot, save);
    unawaited(_run(action, retry: false));
  }

  /// Chooses the session write for [snapshot]: [save], under the open
  /// session's name or, for an unnamed session with content, the next
  /// automatic one; none for an empty unnamed one.
  void _decide(PowerSnapshot snapshot, Future<void> Function() save) {
    if (snapshot.currentSessionName == null && !snapshot.sessionHasContent) {
      _log.info('power: unnamed session is empty, nothing to save');
      _session = null;
      _save = _nothingToSave;
      return;
    }
    _session = snapshot.currentSessionName ?? snapshot.automaticName;
    _save = save;
  }

  /// The session write of an empty unnamed session: none. Kept as the
  /// commit's save so Retry works after a failed flush or storage settle.
  static Future<void> _nothingToSave() async {}

  /// The session write of a shutdown without saving: none. Not
  /// [_nothingToSave], so a Retry asks again.
  static Future<void> _discard() async {}

  /// Whether [snapshot] refuses. A performance being recorded does, unless
  /// the caller [asks] about it or has; one being saved does, unless the
  /// commit [finishes] it, or is to wait for it because it is slow.
  bool _refused(
    PowerSnapshot snapshot, {
    bool asks = false,
    bool finishes = false,
  }) {
    // The leases are read now, at the press, not cached: one can be taken
    // between two of the Storage page's reads.
    final transferring = _storage.transferBesidesRecording;
    // A performance about to start holds its USB drive before the recorder
    // says anything.
    final starting =
        !finishes &&
        !_slow.values.any((slow) => slow.running) &&
        !snapshot.recording &&
        !snapshot.recordingEnding &&
        !transferring &&
        _storage.transferInFlight;
    final refusal = powerRefusal(
      PowerSnapshot(
        takeInFlight:
            starting ||
            snapshot.takeInFlight ||
            (snapshot.recording && !asks) ||
            (snapshot.recordingEnding &&
                !finishes &&
                !_slow.containsKey(snapshot.take)),
        transferInFlight: snapshot.transferInFlight || transferring,
        updateInFlight: snapshot.updateInFlight,
      ),
    );
    if (refusal == null) return false;
    _releaseReset();
    _forget();
    emit(PowerState(phase: PowerPhase.refuse, refusal: refusal));
    return true;
  }

  /// Drops the commit: what it saves and what Retry would do again.
  void _forget() {
    _save = null;
    _session = null;
    _recording = null;
    _recordingSaved = false;
  }

  /// The commit's save wrote the session as [name], not under the name it
  /// was committed with (SEG-138). Called by the save, while it runs.
  void sessionSavedAs(String name) {
    if (state.phase == PowerPhase.saving) _session = name;
  }

  /// Keeps [recording] for the next commit while [finishing] goes on. Once it
  /// is saved, or gone from its folder, no later shutdown asks its drive or
  /// folder about it again. One that fails stays for the next commit to say.
  Future<void> _keepSlow(
    PowerRecording recording,
    Future<Duration?> finishing,
  ) async {
    final slow = _slow[recording.take] = _SlowSave(recording);
    try {
      await finishing;
    } on Object catch (error, stack) {
      _log.error('power: slow recording failed', error: error, stack: stack);
      if (!_moved(error)) {
        slow.running = false;
        return;
      }
    }
    _slow.remove(recording.take);
  }

  /// Finishes [recording], within [recordingLimit]. One that was slow and has
  /// since been renamed, deleted or replaced has nothing left to say: null, as
  /// for one that this stopped.
  Future<Duration?> _finish(PowerRecording recording) async {
    final wasSlow = _slow.containsKey(recording.take);
    final finishing = recording.finish();
    try {
      final stoppedAt = await finishing.timeout(recordingLimit);
      _slow.remove(recording.take);
      return stoppedAt;
    } on TimeoutException {
      unawaited(_keepSlow(recording, finishing));
      rethrow;
    } on Object catch (error) {
      _slow.remove(recording.take);
      if (wasSlow && _moved(error)) return null;
      rethrow;
    }
  }

  static bool _moved(Object error) =>
      error is PerformanceTakeNotSaved && error.moved;

  Future<void> _run(PowerAction action, {required bool retry}) async {
    final watch = clock.stopwatch()..start();
    var slow = false;
    int? stemsPercent;
    final recording = _recording;
    // The commit's own first, while it still plays.
    final unfinished = [
      if (recording != null && !_recordingSaved) recording,
      for (final slow in _slow.values)
        if (slow.recording.take != recording?.take) slow.recording,
    ];
    void reach(PowerStep step) {
      if (isClosed) return;
      emit(
        PowerState(
          phase: PowerPhase.saving,
          action: action,
          step: step,
          session: _session,
          slow: slow,
          recording: recording != null,
          stemsPercent: step == PowerStep.renderStems ? stemsPercent : null,
        ),
      );
    }

    _slowTimer?.cancel();
    _slowTimer = Timer(slowSave, () {
      if (isClosed || state.phase != PowerPhase.saving) return;
      slow = true;
      reach(state.step!);
    });
    // Before the transport stops, so the recording ends as it was playing.
    for (final each in unfinished) {
      reach(PowerStep.finishRecording);
      final Duration? stoppedAt;
      try {
        stoppedAt = await _finish(each);
        if (each == recording) _recordingSaved = true;
      } on Object catch (error, stack) {
        // What Retry finishes again.
        _recording = each;
        _recordingSaved = false;
        _log.error('power: recording failed', error: error, stack: stack);
        if (isClosed) return;
        _set(
          PowerPhase.saveFailed,
          failure: switch (error) {
            TimeoutException() => PowerFailure.recordingSlow,
            PerformanceTakeNotSaved(driveLost: true) =>
              PowerFailure.recordingDrive,
            PerformanceTakeNotSaved(writeFailed: true) =>
              PowerFailure.recordingIncomplete,
            _ => PowerFailure.recording,
          },
        );
        return;
      }
      if (isClosed) return;
      if (stoppedAt != null) {
        _slowTimer?.cancel();
        _turnedAt = clock.now();
        _retrying = retry;
        emit(
          PowerState(
            phase: PowerPhase.recordingStopped,
            action: action,
            recordingLength: stoppedAt,
          ),
        );
        return;
      }
    }
    reach(PowerStep.stopPlayback);
    try {
      _stopTransport();
      reach(PowerStep.saveSettings);
      await _flush(retry: retry);
      // A commit that writes no session has no step for it.
      if (_session != null) reach(PowerStep.writeSession);
      await _save!();
    } on Object catch (error, stack) {
      _log.error('power: save failed', error: error, stack: stack);
      if (!isClosed) _set(PowerPhase.saveFailed);
      return;
    }
    if (isClosed) return;
    final session = _session;
    final savedAt = session == null ? null : clock.now();
    // Held from here to the end: no take, session write or transfer may
    // start once the session is on disk, however long the stems take. Not
    // before, because the session write itself is one of the operations a
    // restart refuses.
    try {
      _guard = _guards.enter(
        GuardKind.restart,
        const GuardScope.internal(),
        purpose: action == PowerAction.restart ? 'restart' : 'shut down',
      );
    } on GuardRefused catch (error) {
      _log.warn('power: $error');
      _set(PowerPhase.saveFailed);
      return;
    }
    if (recording != null) {
      reach(PowerStep.renderStems);
      try {
        await recording.deliver((percent) {
          stemsPercent = percent;
          if (state.step == PowerStep.renderStems) reach(PowerStep.renderStems);
        });
      } on Object catch (error, stack) {
        // The recording and the session are saved; the Library renders the
        // stems when they are asked for.
        _log.error('power: stems failed', error: error, stack: stack);
      }
      if (isClosed) return;
    }
    reach(PowerStep.finishOnDisk);
    // Bounded: a lease that is never released must not hold the
    // non-dismissible Saving face forever. Segno stays on instead.
    try {
      await _storage.settled().timeout(storageSettleLimit);
    } on TimeoutException {
      _log.warn('power: storage still busy after $storageSettleLimit');
      _guard?.release();
      _guard = null;
      if (!isClosed) _set(PowerPhase.saveFailed);
      return;
    }
    if (isClosed) return;
    // What the slow-save threshold is tuned from. The timer runs on through
    // the installer check: a slow check shows the Saving face rather than
    // a screen that takes no touch and shows nothing.
    _log.info('power: saved in ${watch.elapsedMilliseconds} ms');
    if (await _installerBusy()) {
      _log.warn('power: the installer reports an update in progress');
      _refuseForUpdate();
      return;
    }
    if (isClosed) return;
    await _reset(action, session: session, savedAt: savedAt);
  }

  /// Runs a failed reset again, asking the installer first as the save did:
  /// an install may have started since. Stay on, or a second Retry that got
  /// there first, ends it.
  Future<void> _retryReset() async {
    final busy = await _installerBusy();
    if (isClosed || state.phase != PowerPhase.resetFailed) return;
    if (busy) {
      _log.warn('power: the installer reports an update in progress');
      _refuseForUpdate();
      return;
    }
    await _reset(state.action!, session: state.session, savedAt: state.savedAt);
  }

  /// Shows the goodbye face, then restarts or halts. A reset the system
  /// accepted returns, or never returns at all; one that fails leaves the
  /// face for Stay on / Retry.
  Future<void> _reset(
    PowerAction action, {
    required String? session,
    required DateTime? savedAt,
  }) async {
    _slowTimer?.cancel();
    _pedalGoodbye();
    emit(
      PowerState(
        phase: PowerPhase.goodbye,
        action: action,
        session: session,
        savedAt: savedAt,
      ),
    );
    if (_markHold > Duration.zero) {
      await Future<void>.delayed(_markHold);
    }
    if (isClosed) return;
    try {
      await (action == PowerAction.restart ? _reboot() : _powerOff());
    } on UpdateInstallingException catch (error) {
      // An install started during the goodbye hold. Nothing was reset, so
      // the face must not stay on Restarting or Safe to switch off.
      _log.warn('power: $error');
      _refuseForUpdate();
    } on Object catch (error, stack) {
      _log.error('power: helper failed', error: error, stack: stack);
      if (isClosed) return;
      emit(
        PowerState(
          phase: PowerPhase.resetFailed,
          action: action,
          session: session,
          savedAt: savedAt,
        ),
      );
    }
  }

  /// Whether the installer reports an update in progress. A question that
  /// fails reads as no: the helper asks again at the reset and refuses
  /// there, and the Saving face must not hang on the question.
  Future<bool> _installerBusy() async {
    try {
      return await _updateInstalling();
    } on Object catch (error, stack) {
      _log.error('power: installer check failed', error: error, stack: stack);
      return false;
    }
  }

  /// Gives up on the reset, as Segno stays on: the restart guard goes, and a
  /// pedal darkened for the goodbye face lights again.
  void _releaseReset() {
    _guard?.release();
    _guard = null;
    if (state.phase == PowerPhase.goodbye ||
        state.phase == PowerPhase.resetFailed) {
      _pedalResume();
    }
  }

  /// Leaves a committed restart or shutdown for the update refusal: the
  /// session is saved, the restart guard goes, and Segno stays on.
  void _refuseForUpdate() {
    _slowTimer?.cancel();
    _releaseReset();
    _forget();
    if (isClosed) return;
    emit(
      const PowerState(phase: PowerPhase.refuse, refusal: PowerRefusal.update),
    );
  }

  /// Moves to [phase] outside the save, keeping the commit's action and
  /// session once there is a commit.
  void _set(PowerPhase phase, {PowerFailure failure = PowerFailure.session}) {
    _slowTimer?.cancel();
    final committed = phase != PowerPhase.idle && phase != PowerPhase.options;
    emit(
      PowerState(
        phase: phase,
        action: committed ? state.action : null,
        session: committed ? _session : null,
        failure: failure,
      ),
    );
  }

  @override
  Future<void> close() {
    _slowTimer?.cancel();
    _guard?.release();
    return super.close();
  }
}

/// A recording the power flow gave up waiting for.
class _SlowSave(final PowerRecording recording) {
  /// Whether its save is still going on, and so may hold its USB drive.
  bool running = true;
}
