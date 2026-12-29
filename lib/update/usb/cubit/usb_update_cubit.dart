import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/update/usb/usb_update_package.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:update_repository/update_repository.dart';

part 'usb_update_state.dart';

/// Room kept on Internal beyond the package itself for the install.
const int kUsbUpdateSpareBytes = 64 * 1024 * 1024;

/// Updates > Load from USB (#1270 Part 8, pen 33): the packages on the
/// drives that are plugged in, and the install of one.
///
/// Choosing a package refuses during a take (D3), checks Internal has room
/// for it, copies it into staging under a read hold on the drive (eject is
/// refused meanwhile, and a read-only drive serves it), waits for a take that
/// started during the copy to end, and hands the package to the helper, which
/// verifies and stages it exactly as an online update. It then waits in Ready
/// to install like one.
///
/// It lives as long as the app, so a copy goes on when the player leaves the
/// page. The drives are followed only while the page is open.
class UsbUpdateCubit({
  required final StorageRepository _storage,
  required final UpdateRepository _updates,
  required final GuardRegistry _guards,
  required final bool Function() _takeRunning,

  /// How often a take is asked about again while the install waits for it.
  final Duration _takePollInterval = const Duration(milliseconds: 500),
}) extends Cubit<UsbUpdateState> {
  /// Creates a [UsbUpdateCubit]. [_takeRunning] says whether a take is
  /// recording, overdubbing, waiting or counting in; [_guards] knows of a
  /// performance being recorded. [_updates] says whether
  /// an online update is downloading, or another install is still running,
  /// and hears when a copy or an install starts and ends, so the online flow
  /// and restart hold off, and when a package is staged.
  this : super(const UsbUpdateState());

  /// Set from the press until the run ends, so a second press cannot start
  /// a second copy.
  bool _running = false;

  /// Numbers the listings, so a slow one never replaces a newer one.
  int _listing = 0;

  StreamSubscription<List<RemovableVolume>>? _volumes;
  bool _cancelled = false;

  /// How many pages are open: one on its way out can overlap the next.
  int _pages = 0;

  /// The page opened: lists what the plugged-in drives hold, and follows
  /// them until [leave]. A run still going, or one that failed after the
  /// player left, is shown as it stands.
  void open() {
    _pages++;
    if (state.phase == UsbUpdatePhase.closed) {
      emit(const UsbUpdateState(phase: UsbUpdatePhase.reading));
    }
    _volumes ??= _storage.volumes.listen(
      (volumes) => unawaited(_list(volumes)),
    );
  }

  /// The page closed: the drives are no longer followed. A copy or an
  /// install goes on.
  void leave() {
    _pages--;
    if (_pages > 0) return;
    unawaited(_volumes?.cancel());
    _volumes = null;
    if (!_working) emit(const UsbUpdateState());
  }

  /// Back to the list from a failure, or, with the page closed, the end of
  /// it.
  void back() {
    if (state.phase != UsbUpdatePhase.failed) return;
    if (_pages == 0) return emit(const UsbUpdateState());
    emit(state.copyWith(phase: UsbUpdatePhase.reading, clearError: true));
    unawaited(_list(_storage.current));
  }

  /// Copies [package] off its drive and installs it.
  void choose(UsbUpdatePackage package) {
    if (state.phase != UsbUpdatePhase.list || _running) return;
    _running = true;
    _cancelled = false;
    emit(state.copyWith(chosen: package));
    _updates.reportUsbInstall(UsbInstallReport.started);
    unawaited(
      _run(package).whenComplete(() {
        _running = false;
        _updates.reportUsbInstall(UsbInstallReport.ended);
        if (isClosed) return;
        // With the page closed only a failure is kept, for the next time it
        // opens: Updates has the staged build.
        if (_pages == 0 && state.phase != UsbUpdatePhase.failed) {
          emit(const UsbUpdateState());
          return;
        }
        // A cancelled run went back to reading: list the drives as they are
        // now.
        if (state.phase == UsbUpdatePhase.reading) {
          unawaited(_list(_storage.current));
        }
      }),
    );
  }

  /// Stops the copy, or the wait for a take after it. The install that
  /// follows cannot be stopped: RAUC is writing the slot.
  void cancel() {
    if (state.phase != UsbUpdatePhase.copying &&
        state.phase != UsbUpdatePhase.waiting) {
      return;
    }
    _cancelled = true;
  }

  /// Whether the player is recording a loop or a performance, which an
  /// install must not start under.
  bool get _recording =>
      _takeRunning() ||
      _guards.active.any((operation) => operation.kind == GuardKind.capture);

  bool get _working =>
      _running ||
      state.phase == UsbUpdatePhase.copying ||
      state.phase == UsbUpdatePhase.installing;

  Future<void> _list(List<RemovableVolume> volumes) async {
    if (isClosed || _working || state.phase == UsbUpdatePhase.closed) return;
    // A failure stays until Back: it may be what a run left with the page
    // closed, and the drives are read as soon as the page opens.
    if (state.phase == UsbUpdatePhase.failed) return;
    final listing = ++_listing;
    final readable = [
      for (final volume in volumes)
        if (volume.readable) volume,
    ];
    if (readable.isEmpty) {
      emit(const UsbUpdateState(phase: UsbUpdatePhase.noDrive));
      return;
    }
    final label = readable.first.label;
    if (state.phase == UsbUpdatePhase.noDrive) {
      emit(UsbUpdateState(phase: UsbUpdatePhase.reading, driveLabel: label));
    }
    final packages = [
      for (final file in await _storage.listUpdatePackages(readable))
        UsbUpdatePackage.fromFile(file),
    ];
    if (isClosed || _working || state.phase == UsbUpdatePhase.closed) return;
    if (listing != _listing) return;
    if (state.phase == UsbUpdatePhase.failed) return;
    emit(
      UsbUpdateState(
        phase: packages.isEmpty ? UsbUpdatePhase.empty : UsbUpdatePhase.list,
        driveLabel: label,
        packages: packages,
      ),
    );
  }

  Future<void> _run(UsbUpdatePackage package) async {
    if (_recording) {
      return _fail(UsbUpdateError.busy, busyKind: 'capture');
    }
    if (_updates.onlineInstallBusy) {
      return _fail(UsbUpdateError.busy, busyKind: 'other');
    }
    final needed = package.sizeBytes + kUsbUpdateSpareBytes;
    final space = await _storage.space(const StorageDestination.internal());
    if (isClosed) return;
    if (space != null && space.freeBytes < needed) {
      return _fail(UsbUpdateError.noSpace, neededBytes: needed);
    }
    emit(state.copyWith(phase: UsbUpdatePhase.copying, progress: 0));
    final String staged;
    try {
      staged = await _storage.copyUpdatePackage(
        generation: package.generation,
        sourcePath: package.path,
        stagingDirectory: _updates.stagingDirectory,
        cancelled: () => _cancelled,
      );
    } on StorageFailure catch (failure) {
      if (isClosed) return;
      if (_cancelled) return _relist();
      return switch (failure) {
        StorageVolumeLost() => _fail(UsbUpdateError.removed),
        StorageFull() => _fail(UsbUpdateError.noSpace, neededBytes: needed),
        StorageBusy(:final kind) => _fail(
          UsbUpdateError.busy,
          busyKind: kind.name,
        ),
        _ => _fail(UsbUpdateError.failed),
      };
    } on Object {
      return _fail(UsbUpdateError.failed);
    }
    // The player can leave the page and record a loop, or a performance to a
    // drive, while the package copies.
    while (!_cancelled && _recording) {
      if (state.phase != UsbUpdatePhase.waiting) {
        emit(state.copyWith(phase: UsbUpdatePhase.waiting));
      }
      await Future<void>.delayed(_takePollInterval);
    }
    if (_cancelled) {
      // Cancel (or the app's end) came before the install: the helper never
      // sees the package, and the copy goes rather than waiting for the next
      // start.
      _updates.discardPackage(staged);
      if (!isClosed) _relist();
      return;
    }
    emit(state.copyWith(phase: UsbUpdatePhase.installing, progress: 0));
    try {
      await for (final progress in _updates.installPackage(staged)) {
        if (!isClosed) {
          emit(state.copyWith(progress: progress.clamp(0.0, 1.0)));
        }
      }
    } on UpdatePackageRefused catch (refused) {
      final version = refused.version;
      if (refused.refusal != UpdatePackageRefusal.notNewer || version == null) {
        return _fail(UsbUpdateError.unverified);
      }
      final current = await _updates.currentVersion();
      return _fail(
        UsbUpdateError.notNewer,
        refusedVersion: version,
        installedVersion: current,
      );
    } on BootPartitionReadOnlyException {
      return _fail(UsbUpdateError.bootReadOnly);
    } on Object {
      return _fail(UsbUpdateError.failed);
    }
    // Ready to install and the power dialog's staged line read it.
    _updates
      ..stagedDrive = package.generation
      ..reportUsbInstall(UsbInstallReport.staged);
    if (isClosed) return;
    unawaited(_volumes?.cancel());
    _volumes = null;
    emit(state.copyWith(phase: UsbUpdatePhase.staged, progress: 1));
  }

  /// Back to the list, read again once the run has ended: the drives may
  /// have changed meanwhile.
  void _relist() => emit(state.copyWith(phase: UsbUpdatePhase.reading));

  void _fail(
    UsbUpdateError error, {
    String? busyKind,
    int? neededBytes,
    Version? refusedVersion,
    Version? installedVersion,
  }) {
    if (isClosed) return;
    emit(
      state.copyWith(
        phase: UsbUpdatePhase.failed,
        error: error,
        busyKind: busyKind,
        neededBytes: neededBytes,
        refusedVersion: refusedVersion,
        installedVersion: installedVersion,
      ),
    );
  }

  @override
  Future<void> close() async {
    // A copy in flight stops; an install is RAUC's to finish.
    _cancelled = true;
    await _volumes?.cancel();
    return await super.close();
  }
}
