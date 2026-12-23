import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/appliance/power_off/power_host.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:segno/update/usb/cubit/free_drives_cubit.dart';
import 'package:segno/update/usb/cubit/usb_update_cubit.dart';
import 'package:segno/update/usb/usb_update_package.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:update_repository/update_repository.dart';

/// Install from USB (the SysUsbUpdate board): the packages on the plugged-in
/// drive, one picked, and Install and restart.
///
/// Opened from Updates. The app-wide [UsbUpdateCubit] lists the drives while
/// the page is open; leaving it stops neither a copy nor an install.
class UsbUpdatePage extends StatefulWidget {
  /// Creates a [UsbUpdatePage].
  const new({super.key});

  @override
  State<UsbUpdatePage> createState() => _UsbUpdatePageState();
}

class _UsbUpdatePageState extends State<UsbUpdatePage> {
  late final UsbUpdateCubit _usb = context.read<UsbUpdateCubit>();

  @override
  void initState() {
    super.initState();
    _usb.open();
  }

  bool _left = false;

  /// Said as the page starts to close, not when it is gone: a failure seen
  /// here is not shown again on Updates, and one that comes while the page
  /// slides away is kept.
  void _leave() {
    if (_left) return;
    _left = true;
    _usb.leave();
  }

  @override
  void dispose() {
    _leave();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) _leave();
    },
    child: BlocProvider(
      create: (context) => FreeDrivesCubit(
        storage: context.read<StorageRepository>(),
        guards: context.read<GuardRegistry>(),
      ),
      child: const UsbUpdateView(),
    ),
  );
}

/// The page under its [UsbUpdateCubit].
class UsbUpdateView extends StatefulWidget {
  /// Creates a [UsbUpdateView].
  const new({super.key});

  @override
  State<UsbUpdateView> createState() => _UsbUpdateViewState();
}

class _UsbUpdateViewState extends State<UsbUpdateView> {
  /// The package the player picked; null takes the newest one that installs.
  UsbUpdatePackage? _picked;

  /// What the page shows. It holds still while the page closes.
  UsbUpdateState _shown = const UsbUpdateState();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<UsbUpdateCubit>();
    final now = context.watch<UsbUpdateCubit>().state;
    if (ModalRoute.of(context)?.isActive ?? true) _shown = now;
    final state = _shown;
    final installed = context.watch<UpdateCubit>().state.currentVersion;

    bool installs(UsbUpdatePackage package) {
      final version = package.version;
      return version == null || installed == null || version > installed;
    }

    final waiting = state.phase == UsbUpdatePhase.waiting;
    final working =
        state.phase == UsbUpdatePhase.copying ||
        waiting ||
        state.phase == UsbUpdatePhase.installing;
    final staged = state.phase == UsbUpdatePhase.staged;
    // From the copy on, the rows hold still and only the chosen one is lit.
    final locked = working || staged;
    final showsPackages =
        state.packages.isNotEmpty &&
        (state.phase == UsbUpdatePhase.list ||
            locked ||
            state.phase == UsbUpdatePhase.failed);
    final driveFree = context.watch<FreeDrivesCubit>().state.contains(
      state.chosen?.generation,
    );
    final wanted = _picked ?? state.chosen;
    final picked = locked
        ? state.chosen
        : state.packages.contains(wanted) && installs(wanted!)
        ? wanted
        : newestUsbPackage(state.packages.where(installs));

    final (String line, bool problem) = switch (state.phase) {
      UsbUpdatePhase.noDrive => (l10n.updatesUsbNoDrive, false),
      UsbUpdatePhase.reading ||
      UsbUpdatePhase.closed => (l10n.updatesUsbReading, false),
      UsbUpdatePhase.empty => (l10n.updatesUsbEmpty(state.driveLabel), false),
      UsbUpdatePhase.copying => (l10n.updatesUsbCopying, false),
      UsbUpdatePhase.waiting => (
        l10n.operationBusy(GuardKind.capture.name),
        false,
      ),
      UsbUpdatePhase.installing => (l10n.updatesUsbInstalling, false),
      UsbUpdatePhase.staged => (
        driveFree
            ? '${l10n.updatesPanelReady}. ${l10n.updatesUsbRemoveDrive}'
            : l10n.updatesPanelReady,
        false,
      ),
      UsbUpdatePhase.failed => (usbUpdateFailure(l10n, state), true),
      UsbUpdatePhase.list => (
        installed == null
            ? l10n.usbUpdateFootUnknown
            : l10n.usbUpdateFoot('$installed'),
        false,
      ),
    };
    final copying = state.phase == UsbUpdatePhase.copying;
    final action = switch (state.phase) {
      UsbUpdatePhase.list when picked != null => () => cubit.choose(picked),
      UsbUpdatePhase.copying || UsbUpdatePhase.waiting => cubit.cancel,
      UsbUpdatePhase.failed => cubit.back,
      // The power flow's restart: refused during a take, and the session is
      // saved first. A refusal leaves the page here, so a second press can
      // try again.
      UsbUpdatePhase.staged => () => requestRestart(context),
      _ => null,
    };

    return BlocListener<UsbUpdateCubit, UsbUpdateState>(
      // A package staged ends the run in Ready to install: the restart is
      // asked for at once, and Install and restart asks again if the power
      // flow refused it (a take running) or the save failed. Only for a page
      // that is still open: a player who left, even a moment ago, has not
      // asked for a restart now.
      listenWhen: (previous, current) =>
          previous.phase == UsbUpdatePhase.installing &&
          current.phase == UsbUpdatePhase.staged,
      listener: (context, _) {
        if (ModalRoute.of(context)?.isActive ?? true) requestRestart(context);
      },
      child: SetupFrame(
        title: l10n.setupInstallFromUsb,
        // Scrolls only on a screen shorter than the console's.
        body: SingleChildScrollView(
          child: SetupBlock(
            key: const Key('usb_update_block'),
            title: state.driveLabel.isEmpty
                ? l10n.updatesUsbChoose
                : l10n.usbUpdateOnDrive(state.driveLabel),
            children: [
              if (showsPackages)
                for (final (index, package) in state.packages.indexed)
                  SetupPickRow(
                    key: Key('usb_update_package_$index'),
                    label: package.version == null
                        ? package.name
                        : 'Segno ${package.version}',
                    sub: usbPackageLine(l10n, package, installed),
                    selected: package == picked,
                    minHeight: 104,
                    labelSize: 30,
                    leading: SetupGlyphIcon(
                      SetupGlyph.usb,
                      size: 32,
                      stroke: 2.2,
                      color: context.setupPalette.muted,
                    ),
                    // While a package copies or installs only it stays lit.
                    onTap: !installs(package) || (locked && package != picked)
                        ? null
                        : () {
                            if (!locked) setState(() => _picked = package);
                          },
                  ),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            line,
                            key: const Key('usb_update_line'),
                            style: SetupText.help(context).copyWith(
                              fontSize: 21,
                              color: problem
                                  ? context.setupPalette.amber
                                  : context.setupPalette.muted,
                            ),
                          ),
                          if (working && !waiting) ...[
                            const SizedBox(height: 10),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(3),
                              child: LinearProgressIndicator(
                                key: const Key('usb_update_progress'),
                                minHeight: 6,
                                // The copy cannot say how far it is; the
                                // install can.
                                value: copying ? null : state.progress,
                                color: context.setupPalette.ink,
                                backgroundColor: context.setupPalette.track,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 24),
                    SetupMorphButton(
                      key: const Key('usb_update_action'),
                      anchor: SetupMorphAnchor.end,
                      primary: !copying && !waiting,
                      label: switch (state.phase) {
                        UsbUpdatePhase.copying ||
                        UsbUpdatePhase.waiting => l10n.cancel,
                        UsbUpdatePhase.failed => l10n.updatesUsbBack,
                        _ => l10n.updatesPageInstallRestart,
                      },
                      onTap: action,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The package Install from USB picks before the player does: the highest
/// version among [packages], with a package that names no version after
/// every one that does. Ties keep the first, in file-name order.
UsbUpdatePackage? newestUsbPackage(Iterable<UsbUpdatePackage> packages) {
  UsbUpdatePackage? newest;
  for (final package in packages) {
    final version = package.version;
    final best = newest?.version;
    if (newest == null ||
        (version != null && (best == null || version > best))) {
      newest = package;
    }
  }
  return newest;
}

/// A package row's line: its size, or why it does not install.
String usbPackageLine(
  AppLocalizations l10n,
  UsbUpdatePackage package,
  Version? installed,
) {
  final version = package.version;
  if (version != null && installed != null) {
    if (version < installed) return l10n.usbUpdateOlder('$installed');
    if (version == installed) return l10n.usbUpdateSame;
  }
  return l10n.updatesUsbMegabytes(_megabytes(package.sizeBytes));
}

/// Why a package was not installed, in words.
String usbUpdateFailure(AppLocalizations l10n, UsbUpdateState state) =>
    switch (state.error) {
      UsbUpdateError.unverified => l10n.updatesUsbUnverified,
      UsbUpdateError.notNewer => l10n.updatesUsbNotNewer(
        '${state.refusedVersion ?? ''}',
        '${state.installedVersion ?? ''}',
      ),
      UsbUpdateError.removed => l10n.updatesUsbRemoved,
      UsbUpdateError.noSpace => l10n.updatesUsbNoSpace(
        l10n.updatesUsbMegabytes(_megabytes(state.neededBytes ?? 0)),
      ),
      UsbUpdateError.busy => l10n.operationBusy(state.busyKind ?? 'other'),
      UsbUpdateError.bootReadOnly => l10n.updatesPageBootReadOnly,
      UsbUpdateError.failed || null => l10n.updatesUsbFailed,
    };

/// Whole megabytes, rounded up: a size is never said as less than it is.
int _megabytes(int bytes) => (bytes + (1 << 20) - 1) >> 20;
