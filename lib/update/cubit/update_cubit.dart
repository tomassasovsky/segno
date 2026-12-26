import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:update_repository/update_repository.dart';

part 'update_state.dart';

/// Where the helper's progress hands over from the download to RAUC's slot
/// write (`segno-update-ctl` maps the download to 0-40%). Past it the install
/// cannot be cancelled.
const kUpdateInstallStartsAt = 0.4;

/// Drives the opt-in update UX: a passive read-only availability check that
/// powers the startup notification, plus the user-triggered download/stage and
/// apply. Nothing downloads or installs without an explicit call to
/// [startDownload]; only [check] runs automatically (and only when
/// [UpdateState.autoCheck] is on). Install and restart is the power flow's
/// restart (`PowerCubit.restart`), which saves the session first; the
/// helper's reboot boots a staged slot whenever one is staged.
///
/// It also reports what the last run left behind instead of hiding it: an
/// install cut off by a crash or a power loss ([UpdatePhase.interrupted]) and
/// a staged build that did not start ([UpdateState.rollback]).
class UpdateCubit({
  required final UpdateRepository _updates,
  required final SettingsRepository _settings,

  /// How often RAUC is asked again while it reports an install that an
  /// earlier run started ([UpdateState.raucInstalling]).
  final Duration _installPollInterval = const Duration(seconds: 2),
}) extends Cubit<UpdateState> {
  /// Creates an [UpdateCubit]. Off until [load] restores preferences and (when
  /// auto-check is on) runs the first check. Follows what a USB install
  /// reports through [_updates] from the start.
  this : super(const UpdateState()) {
    _usbReports = _updates.usbInstallReports.listen(
      (report) => switch (report) {
        UsbInstallReport.started => _setUsbInstalling(working: true),
        UsbInstallReport.ended => _setUsbInstalling(working: false),
        UsbInstallReport.staged => unawaited(_showStaged()),
      },
    );
  }

  late final StreamSubscription<UsbInstallReport> _usbReports;

  @override
  void onChange(Change<UpdateState> change) {
    super.onChange(change);
    // What a USB install refuses on, kept where it can read it.
    final next = change.nextState;
    _updates.onlineInstallBusy =
        next.phase == UpdatePhase.downloading || next.raucInstalling;
  }

  Future<void>? _loadFuture;

  /// The download in flight, so [cancelDownload] can stop it.
  StreamSubscription<double>? _download;

  /// Completes [startDownload]'s future however the download ends.
  Completer<void>? _downloadDone;

  /// Restores persisted preferences, reads what the last run left behind
  /// and, if auto-check is enabled and the platform is supported, runs the
  /// first read-only check. Idempotent.
  Future<void> load() => _loadFuture ??= _restore();

  Future<void> _restore() async {
    final autoCheck = await _settings.loadUpdateAutoCheck();
    final dismissed = await _settings.loadDismissedUpdateVersions();
    final savedChannel = await _settings.loadUpdateChannel();
    if (savedChannel != null) {
      await _updates.setChannel(savedChannel);
    }
    final current = await _updates.currentVersion();
    // Nothing in this run has started an install yet, so an install RAUC
    // reports now was started by an earlier one and is still writing. Asked
    // before the recovery: an install RAUC finishes in between is then
    // either staged by the recovery or followed to its end and settled.
    final raucInstalling = await _updates.installInProgress();
    final recovery = await _updates.recover();
    var rollback = await _settings.loadUpdateRollback();
    if (rollback != null && !(rollback.attempted > current)) {
      // The build that did not start is running now: the notice is stale.
      rollback = null;
      await _saveOrReport(_settings.clearUpdateRollback);
    }
    final rolledBack = recovery.rolledBack;
    if (rolledBack != null) {
      // Reported once by the helper, so kept until the notice is dismissed.
      rollback = (attempted: rolledBack, restored: current);
      await _saveOrReport(
        () => _settings.saveUpdateRollback(
          attempted: rolledBack,
          restored: current,
        ),
      );
    }
    var interrupted = recovery.interrupted;
    if (interrupted != null && await _updates.stagedVersion() > current) {
      // Something else staged a build since; the cut-off attempt is moot.
      await _updates.clearInterrupted();
      interrupted = null;
    }
    if (isClosed) return;
    emit(
      state.copyWith(
        supported: _updates.isSupported,
        channel: _updates.channel,
        currentVersion: current,
        autoCheck: autoCheck,
        dismissed: dismissed,
        rollback: rollback,
        interrupted: interrupted,
        phase: interrupted == null ? null : UpdatePhase.interrupted,
        raucInstalling: raucInstalling,
      ),
    );
    if (raucInstalling) unawaited(_followRaucInstall());
    // An interrupted install waits for the player's Retry or Cancel; a check
    // now would paper over it with a fresh offer.
    if (autoCheck && _updates.isSupported && interrupted == null) {
      await check();
    }
  }

  /// After this run's own install ended without staging (its helper died
  /// past the download, or a USB run failed), RAUC may still be writing, and
  /// the power flow can find it writing one this state does not know of:
  /// asks once, and follows it while it is. Completes when it has ended.
  Future<void> recheckRaucInstall() async {
    if (state.raucInstalling) return;
    final installing = await _updates.installInProgress();
    // Another path may have started following meanwhile.
    if (!installing || isClosed || state.raucInstalling) return;
    emit(state.copyWith(raucInstalling: true));
    await _followRaucInstall();
  }

  /// Asks RAUC again every poll interval until it no longer reports
  /// an install, then settles what it left.
  Future<void> _followRaucInstall() async {
    do {
      await Future<void>.delayed(_installPollInterval);
      if (isClosed) return;
    } while (await _updates.installInProgress());
    await _settleRaucInstall();
  }

  /// Clears [UpdateState.raucInstalling] with what the install left (#1507).
  /// The helper that started it is gone, so nothing in this run saw it end:
  /// asking for the cut-off install has the helper stage one RAUC finished,
  /// and the page then offers Install and restart. An install RAUC did not
  /// finish stays cut off. With neither, the phase stays, unless it named
  /// a cut-off install that is no longer on record.
  Future<void> _settleRaucInstall() async {
    final interrupted = await _updates.interruptedInstall();
    final current = await _updates.currentVersion();
    final staged = await _updates.stagedVersion();
    if (isClosed) return;
    if (staged > current) {
      emit(_stagedState(staged, current).copyWith(raucInstalling: false));
    } else if (interrupted != null) {
      emit(
        state.copyWith(
          phase: UpdatePhase.interrupted,
          interrupted: interrupted,
          clearError: true,
          raucInstalling: false,
        ),
      );
    } else {
      // Nothing is on record any more: an Update paused from before would
      // name an attempt that is gone.
      emit(
        state.copyWith(
          raucInstalling: false,
          phase: state.phase == UpdatePhase.interrupted
              ? UpdatePhase.idle
              : null,
          clearInterrupted: true,
        ),
      );
    }
  }

  /// This state with [staged] in the inactive slot, ready to install.
  UpdateState _stagedState(Version staged, Version current) => state.copyWith(
    phase: UpdatePhase.staged,
    available: UpdateManifest(
      version: staged,
      bundle: '',
      channel: _updates.channel,
    ),
    currentVersion: current,
    progress: 1,
    clearError: true,
    clearInterrupted: true,
  );

  /// Runs a read-only availability check (no download, no install). No-op on an
  /// unsupported platform.
  Future<void> check() async {
    if (!_updates.isSupported || _download != null) return;
    final wasInterrupted = state.phase == UpdatePhase.interrupted;
    emit(
      state.copyWith(
        phase: UpdatePhase.checking,
        clearError: true,
        clearInterrupted: true,
      ),
    );
    // Checking instead of Retry or Discard still settles the cut-off
    // attempt, or "Update paused" would return on every start. Not while
    // RAUC is still writing it: its record is what lets the helper stage it
    // once RAUC finishes.
    if (wasInterrupted && !state.raucInstalling) {
      await _updates.clearInterrupted();
    }
    try {
      final manifest = await _updates.checkForUpdate();
      if (isClosed) return;
      if (manifest != null) {
        emit(state.copyWith(phase: UpdatePhase.available, available: manifest));
        return;
      }
      // Nothing newer to download — but a prior stage may still be waiting for
      // "Restart to apply" (staged > current after reconcile clears rollbacks).
      final current = await _updates.currentVersion();
      final staged = await _updates.stagedVersion();
      if (isClosed) return;
      if (staged > current) {
        emit(
          state.copyWith(
            phase: UpdatePhase.staged,
            available: UpdateManifest(
              version: staged,
              bundle: '',
              channel: _updates.channel,
            ),
            currentVersion: current,
          ),
        );
        return;
      }
      emit(
        state.copyWith(
          phase: UpdatePhase.upToDate,
          clearAvailable: true,
          currentVersion: current,
        ),
      );
    } on Object catch (error) {
      if (!isClosed) {
        emit(
          state.copyWith(
            phase: UpdatePhase.error,
            errorMessage: '$error',
            failure: UpdateFailure.check,
          ),
        );
      }
    }
  }

  /// Downloads and stages the available bundle to the inactive slot, tracking
  /// progress. Opt-in — call only from an explicit user action. No-op when no
  /// update is available, one is already downloading, or another install is
  /// running (a USB package, or one RAUC is still writing). Completes when the
  /// download is staged, fails, or is cancelled.
  Future<void> startDownload() {
    final manifest = state.available;
    if (manifest == null ||
        _download != null ||
        state.usbInstalling ||
        state.raucInstalling) {
      return Future.value();
    }
    emit(
      state.copyWith(
        phase: UpdatePhase.downloading,
        progress: 0,
        clearError: true,
        clearStagedDrive: true,
      ),
    );
    final done = _downloadDone = Completer<void>();
    _download = _updates
        .downloadAndStage(manifest)
        .listen(
          (progress) {
            if (!isClosed) {
              emit(state.copyWith(progress: progress.clamp(0.0, 1.0)));
            }
          },
          onError: (Object error) {
            _endDownload();
            if (!isClosed) {
              emit(
                state.copyWith(
                  phase: UpdatePhase.error,
                  errorMessage: '$error',
                  failure: error is BootPartitionReadOnlyException
                      ? UpdateFailure.bootReadOnly
                      : UpdateFailure.download,
                ),
              );
              unawaited(recheckRaucInstall());
            }
          },
          onDone: () {
            _endDownload();
            if (!isClosed) {
              emit(state.copyWith(phase: UpdatePhase.staged, progress: 1));
            }
          },
          cancelOnError: true,
        );
    return done.future;
  }

  /// Stops the download in flight and returns to the offer with nothing
  /// staged. The helper is killed rather than asked, and a kill leaves its
  /// attempt record behind for the next start to find; a cancel the player
  /// chose is not an interruption, so that record is cleared here.
  Future<void> cancelDownload() async {
    // Past the download RAUC is writing the slot, and its daemon cannot be
    // stopped: killing the helper would only hide an install still running.
    if (_download == null || state.progress >= kUpdateInstallStartsAt) return;
    await _download?.cancel();
    _endDownload();
    await _updates.clearInterrupted();
    if (isClosed) return;
    emit(state.copyWith(phase: UpdatePhase.available, progress: 0));
  }

  void _endDownload() {
    _download = null;
    final done = _downloadDone;
    _downloadDone = null;
    if (done != null && !done.isCompleted) done.complete();
  }

  /// Whether a package from a USB drive is being copied or installed
  /// (#1270 Part 8); the online flow holds off meanwhile.
  void _setUsbInstalling({required bool working}) {
    if (isClosed || state.usbInstalling == working) return;
    emit(state.copyWith(usbInstalling: working));
    if (!working) unawaited(recheckRaucInstall());
  }

  /// A package installed from a USB drive (#1270 Part 8) lands in Ready to
  /// install, as a download does.
  Future<void> _showStaged() async {
    final current = await _updates.currentVersion();
    final staged = await _updates.stagedVersion();
    if (isClosed || !(staged > current)) return;
    emit(
      _stagedState(staged, current).copyWith(stagedDrive: _updates.stagedDrive),
    );
  }

  /// Retries an install that was cut off: forgets the cut-off attempt, looks
  /// again, and downloads what the check offers. The check may find the
  /// build gone or superseded; it then shows what it found instead.
  Future<void> retryInterrupted() async {
    // While RAUC is still writing it, the install is not cut off yet.
    if (state.phase != UpdatePhase.interrupted || state.raucInstalling) return;
    // Leaves interrupted before the first await, so a second press is a
    // no-op rather than a second check racing the download.
    emit(state.copyWith(phase: UpdatePhase.checking, clearInterrupted: true));
    await _updates.clearInterrupted();
    if (isClosed) return;
    await check();
    if (state.phase == UpdatePhase.available) await startDownload();
  }

  /// Drops an install that was cut off. Nothing was changed by it; the panel
  /// goes back to plain Software updates.
  Future<void> discardInterrupted() async {
    if (state.phase != UpdatePhase.interrupted || state.raucInstalling) return;
    await _updates.clearInterrupted();
    if (isClosed) return;
    emit(state.copyWith(phase: UpdatePhase.idle, clearInterrupted: true));
  }

  /// Runs a [save] of [load]'s, reporting one that fails: the page still
  /// shows what was found.
  Future<void> _saveOrReport(Future<void> Function() save) async {
    try {
      await save();
    } on KeyValueStoreException catch (error, stackTrace) {
      if (!isClosed) addError(error, stackTrace);
    }
  }

  /// Dismisses the rolled-back notice for good.
  Future<void> dismissRollback() async {
    if (state.rollback == null) return;
    emit(state.copyWith(clearRollback: true));
    await _settings.clearUpdateRollback();
  }

  /// Records that the user dismissed the notification for [version], so it will
  /// not be shown again until a newer version appears.
  Future<void> dismiss(Version version) async {
    if (state.dismissed.contains(version)) return;
    final next = {...state.dismissed, version};
    emit(state.copyWith(dismissed: next));
    await _settings.saveDismissedUpdateVersions(next);
  }

  /// Sets and persists whether the passive check runs automatically.
  Future<void> setAutoCheck({required bool value}) async {
    if (value != state.autoCheck) emit(state.copyWith(autoCheck: value));
    await _settings.saveUpdateAutoCheck(value: value);
  }

  /// Switches between the experimental and production update channels.
  /// Persists the choice, writes the appliance override the OTA helper reads,
  /// clears any in-flight offer from the previous channel, and re-checks.
  /// No-op while an update downloads or installs: switching would abandon
  /// it, or forget the record of an install RAUC is still writing.
  Future<void> setExperimentalChannel({required bool value}) async {
    if (state.installInFlight) return;
    final channel = value ? 'experimental' : 'production';
    if (channel == state.channel) return;
    // Saved first: a save that fails leaves the channel as the page shows it.
    await _settings.saveUpdateChannel(channel);
    if (state.phase == UpdatePhase.interrupted) {
      await _updates.clearInterrupted();
    }
    await _updates.setChannel(channel);
    if (isClosed) return;
    emit(
      state.copyWith(
        channel: channel,
        phase: UpdatePhase.idle,
        clearAvailable: true,
        clearError: true,
        clearInterrupted: true,
      ),
    );
    if (_updates.isSupported) await check();
  }

  @override
  Future<void> close() async {
    // Closing kills a download in flight rather than leaving the helper
    // running for a cubit that can no longer report it.
    await _usbReports.cancel();
    await _download?.cancel();
    _endDownload();
    return await super.close();
  }
}
