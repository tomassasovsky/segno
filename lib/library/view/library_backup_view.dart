import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/library/cubit/library_sounds_cubit.dart';
import 'package:segno/library/view/library_audio_sheets.dart';
import 'package:segno/library/view/library_drive_sheet.dart';
import 'package:segno/library/view/library_list.dart';
import 'package:segno/library/view/library_sessions_tab.dart';
import 'package:segno/library/view/library_sounds_card.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/session/session.dart';
import 'package:segno/theme/page_transitions.dart';
import 'package:segno/theme/theme.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';

/// `Back up to USB` for [summary]. With a drive there to take the copy, the
/// open session is saved first, so the drive holds what plays (SEG-177); a
/// save that fails backs nothing up, and the page's line says why. When that
/// save would take audio away from the session, what plays goes to a session
/// of its own instead, which the notice names, and the drive gets [summary]
/// as it was (SEG-138).
Future<void> backUpLibrarySession(
  BuildContext context,
  SessionSummary summary,
) async {
  final l10n = context.l10n;
  final library = context.read<LibraryCubit>();
  final session = context.read<SessionCubit>();
  await library.backUp(
    id: summary.id,
    name: summary.name,
    purpose: l10n.libraryBackupPurpose(summary.name),
    saveFirst: summary.id != session.state.currentSessionId
        ? null
        : () async {
            await session.saveKeepingAudio();
            return session.state.status != SessionStatus.failure;
          },
  );
}

/// A running backup in place of the selected session's buttons: `Backing
/// up Evening loop…` (or `Saving, then backing up Evening loop…` for the
/// open session), the bar and `Cancel`.
class LibraryBackupProgress extends StatelessWidget {
  /// Creates the progress of [backup].
  const new({required this.backup, this.savedFirst = false, super.key});

  /// The running backup.
  final LibraryBackupRunning backup;

  /// Whether the open session was saved before the copy (SEG-177).
  final bool savedFirst;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LibraryProgressLine(
      key: const Key('library_backup_progress'),
      barKey: const Key('library_backup_bar'),
      label: savedFirst
          ? l10n.libraryBackingUpSaved(backup.name)
          : l10n.libraryBackingUp(backup.name),
      fraction: backup.fraction,
      action: LibraryButton(
        key: const Key('library_backup_cancel'),
        label: l10n.cancel,
        onTap: context.read<LibraryCubit>().cancelBackup,
      ),
    );
  }
}

/// A copy that runs, in place of the buttons that started it: what it
/// copies, the bar, and an action when it has one.
class LibraryProgressLine extends StatelessWidget {
  /// Creates the line reading [label].
  const new({
    required this.barKey,
    required this.label,
    this.fraction,
    this.action,
    super.key,
  });

  /// The bar's key.
  final Key barKey;

  /// What is being copied.
  final String label;

  /// The share copied, or null when the copy cannot say how far it is.
  final double? fraction;

  /// What stands after the bar, or null.
  final Widget? action;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 64,
    child: Row(
      spacing: 24,
      children: [
        Expanded(
          child: AppText(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.stagePalette.muted,
              fontSize: 22,
              height: 1.2,
            ),
          ),
        ),
        SizedBox(
          width: 212,
          height: 6,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              key: barKey,
              value: fraction,
              backgroundColor: context.stagePalette.edge,
              color: context.stagePalette.ink,
            ),
          ),
        ),
        ?action,
      ],
    ),
  );
}

/// Asks what to do about [backup]: which drive, one of its name on it, or a
/// copy that stopped (or, with no drive at all, `Connect a USB drive`), and
/// hands the answer to the Library cubit. Dismissing it is Cancel.
Future<void> showLibraryBackupQuestion(
  BuildContext context,
  LibraryBackup backup,
) async {
  final cubit = context.read<LibraryCubit>();
  switch (backup) {
    case LibraryBackupChoosingDrive():
      final drive = await askLibraryDrive(context);
      if (cubit.isClosed) return;
      drive == null
          ? cubit.cancelBackup()
          : await cubit.chooseBackupDrive(drive);
    case LibraryBackupInterrupted(:final problem, :final blockedBy):
      final l10n = context.l10n;
      final again = await showSystemSheet<bool>(
        context,
        builder: (_) => LibraryBackupRetrySheet(
          key: const Key('library_backup_interrupted'),
          title: problem == LibraryBackupProblem.noDrive
              ? l10n.libraryConnectUsb
              : l10n.libraryBackupInterrupted,
          body: switch (problem) {
            LibraryBackupProblem.noDrive => l10n.libraryBackupNoDrive,
            LibraryBackupProblem.driveLost => l10n.libraryBackupDriveLost,
            LibraryBackupProblem.full => l10n.libraryBackupFull,
            LibraryBackupProblem.readOnly => l10n.libraryBackupReadOnly,
            LibraryBackupProblem.tooLargeForDrive =>
              l10n.libraryAudioTooLargeForDrive,
            LibraryBackupProblem.busy => l10n.operationBusy(
              blockedBy?.name ?? 'other',
            ),
            LibraryBackupProblem.failed => l10n.libraryBackupFailed,
          },
          cancelKey: const Key('library_backup_dialog_cancel'),
          retryKey: const Key('library_backup_retry'),
        ),
      );
      if (cubit.isClosed) return;
      again ?? false ? await cubit.retryBackup() : cubit.cancelBackup();
    default:
      final policy = await showSystemSheet<ConflictPolicy>(
        context,
        builder: (context) => LibraryBackupClashSheet(
          key: const Key('library_backup_conflict'),
          title: context.l10n.libraryBackupConflictTitle,
          name: backup.name,
          cancelKey: const Key('library_backup_dialog_cancel'),
          replaceKey: const Key('library_backup_replace'),
          keepBothKey: const Key('library_backup_keep_both'),
        ),
      );
      if (cubit.isClosed) return;
      policy == null
          ? cubit.cancelBackup()
          : await cubit.resolveBackupConflict(policy);
  }
}

/// The question when the drive already holds [name], as `LibSoundsClash`
/// asks it: Replace, or Keep both. Pops the [ConflictPolicy], or null for
/// Cancel.
class LibraryBackupClashSheet extends StatelessWidget {
  /// Creates the sheet.
  const new({
    required this.title,
    required this.name,
    required this.cancelKey,
    required this.replaceKey,
    required this.keepBothKey,
    super.key,
  });

  /// What is already there.
  final String title;

  /// Its name.
  final String name;

  /// Cancel's key.
  final Key cancelKey;

  /// Replace's key.
  final Key replaceKey;

  /// Keep both's key.
  final Key keepBothKey;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return QuestionSheet(
      title: title,
      name: name,
      body: l10n.libraryClashLine,
      cancelKey: cancelKey,
      answers: [
        SystemButton(
          key: replaceKey,
          label: l10n.libraryBackupReplace,
          onPressed: () => Navigator.of(context).pop(ConflictPolicy.replace),
        ),
        SystemButton(
          key: keepBothKey,
          label: l10n.libraryAudioKeepBoth,
          primary: true,
          onPressed: () => Navigator.of(context).pop(ConflictPolicy.keepBoth),
        ),
      ],
    );
  }
}

/// Why a copy to the drive stopped, and Retry. Pops true to try again,
/// or null for Cancel.
class LibraryBackupRetrySheet extends StatelessWidget {
  /// Creates the sheet.
  const new({
    required this.title,
    required this.body,
    required this.cancelKey,
    required this.retryKey,
    super.key,
  });

  /// What is wrong.
  final String title;

  /// What it means for the player's work.
  final String body;

  /// Cancel's key.
  final Key cancelKey;

  /// Retry's key.
  final Key retryKey;

  @override
  Widget build(BuildContext context) => QuestionSheet(
    title: title,
    body: body,
    cancelKey: cancelKey,
    answers: [
      SystemButton(
        key: retryKey,
        label: context.l10n.libraryBackupRetry,
        primary: true,
        onPressed: () => Navigator.of(context).pop(true),
      ),
    ],
  );
}

/// Opens the Backups page over the Library, reading the drive's backups.
/// Leaving it goes back to the Library's sessions; a restore leaves it with
/// the restored session selected.
Future<void> openLibraryBackups(BuildContext context) async {
  final library = context.read<LibraryCubit>()
    ..setLocation(LibraryLocation.usb);
  final presets = context.read<FxPresetsCubit>();
  await Navigator.of(context).push(
    desktopPageRoute<void>(
      (_) => MultiBlocProvider(
        providers: [
          BlocProvider.value(value: library),
          BlocProvider.value(value: presets),
          BlocProvider(
            create: (_) =>
                LibrarySoundsCubit(storage: context.read<StorageRepository>())
                  ..watchDrives(),
          ),
        ],
        child: const LibraryBackupsPage(),
      ),
    ),
  );
  if (!library.isClosed) library.setLocation(LibraryLocation.internal);
}

/// The Backups page (SEG-235, `Library: backups on a USB drive`): the
/// drive's backups in one section, `On <drive> · N backups` with its free
/// space, a row per backup, and `Restore to Library`, which adds the chosen
/// backup as a new session and replaces nothing.
class LibraryBackupsPage extends StatelessWidget {
  /// Creates the page.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return BlocListener<LibraryCubit, LibraryState>(
      // A restore lands in the Library, selected there.
      listenWhen: (previous, current) =>
          previous.restoredId != current.restoredId &&
          current.restoredId != null,
      listener: (context, _) {
        final page = ModalRoute.of(context);
        // Already leaving: another pop would take the Library with it.
        if (page == null || !page.isActive) return;
        // A question or a copy of sounds goes on first; the page then stays,
        // and the session is there when the player goes back.
        if (page.isCurrent &&
            context.read<LibrarySoundsCubit>().state.copy !=
                LibrarySoundsCopy.copying) {
          Navigator.of(context).pop();
        } else {
          context.read<LibraryCubit>().setLocation(LibraryLocation.usb);
        }
      },
      child: Material(
        type: MaterialType.transparency,
        child: ColoredBox(
          color: context.stagePalette.band,
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox.fromSize(
                key: const Key('library_backups_page'),
                size: kLibraryCanvas,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LibraryHeader(
                      leading: LibraryHeaderButton.back(
                        key: const Key('library_backups_back'),
                        semanticLabel: l10n.loopSettingsBack,
                        onTap: () => Navigator.of(context).pop(),
                      ),
                      title: Align(
                        alignment: Alignment.centerLeft,
                        child: LibraryTitle(l10n.libraryBackupsTitle),
                      ),
                    ),
                    const Expanded(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(24, 14, 24, 18),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 14,
                          children: [
                            Flexible(child: LibraryBackupSection()),
                            LibrarySoundsCard(),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The Backups page's one section: radius 18 on the well colour, 18 and 22
/// in. With a readable drive, its heading, rows and the restore line; else
/// why there is nothing to show.
class LibraryBackupSection extends StatelessWidget {
  /// Creates the section.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final readable = context.select<LibraryCubit, bool>(
      (c) => c.state.hasReadableVolume,
    );
    final unusable = context.select<LibraryCubit, RemovableVolume?>(
      (c) => c.state.unusableVolume,
    );
    final restoreFailed = context.select<LibraryCubit, bool>(
      (c) => c.state.restoreError != null,
    );
    return Container(
      key: const Key('library_backups'),
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
      decoration: BoxDecoration(
        color: context.libraryPalette.well,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: context.stagePalette.bandRule, width: 2),
      ),
      child: switch ((readable, unusable)) {
        (true, _) => const LibraryBackupList(),
        (false, final unusable) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 22,
          children: [
            if (unusable == null)
              const LibraryConnectUsb()
            else
              LibraryUnusableUsb(volume: unusable),
            // The drive went away while a restore read it.
            if (restoreFailed)
              AppText(
                context.l10n.libraryRestoreFailed,
                key: const Key('library_restore_line'),
                style: TextStyle(
                  color: context.libraryPalette.failure,
                  fontSize: 22,
                  height: 1.3,
                ),
              ),
          ],
        ),
      },
    );
  }
}

/// The drive's backups: `On <drive> · N backups` and its free space, a row
/// per backup, 12 apart, and the restore line with `Restore to Library`,
/// which gives way to `Restoring Evening loop…` and the bar while it runs.
class LibraryBackupList extends StatelessWidget {
  /// Creates the list.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<LibraryCubit>().state;
    final cubit = context.read<LibraryCubit>();
    final drive = state.backupsVolume;
    final free = state.driveFreeBytes;
    final restoreLine = switch (state.restoreError) {
      null => l10n.libraryRestoreAdds,
      LibraryRestoreError.busy => l10n.operationBusy(
        state.restoreBlockedBy!.name,
      ),
      _ => l10n.libraryRestoreFailed,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state.readableVolumes.length > 1) ...[
          LibraryBackupDrives(
            drives: state.readableVolumes,
            shown: drive?.generation,
          ),
          const SizedBox(height: 14),
        ],
        Row(
          children: [
            Expanded(
              child: AppText(
                l10n.libraryBackupsOn(switch (drive?.label) {
                  final label? when label.isNotEmpty => label,
                  _ => l10n.libraryUsbDrive,
                }, state.backups.length),
                key: const Key('library_backups_heading'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.stagePalette.ink,
                  fontSize: 26,
                  fontWeight: FontWeight.w700,
                  height: 1.2,
                ),
              ),
            ),
            if (free != null)
              AppText(
                l10n.storageFreeGigabytes(free / 1000000000),
                key: const Key('library_backups_free'),
                style: TextStyle(
                  color: context.stagePalette.muted,
                  fontSize: 20,
                  height: 1.2,
                ),
              ),
          ],
        ),
        const SizedBox(height: 14),
        if (state.backups.isEmpty)
          AppText(
            l10n.libraryBackupsEmpty,
            key: const Key('library_backups_empty'),
            style: TextStyle(
              color: context.stagePalette.muted,
              fontSize: 22,
              height: 1.4,
            ),
          )
        else
          // The rows take what the page leaves and scroll past it.
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 720),
              child: ListView.separated(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                itemCount: state.backups.length,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (context, i) {
                  final backup = state.backups[i];
                  return LibraryBackupRow(
                    key: Key('library_backup_${backup.id}'),
                    backup: backup,
                    selected: backup.id == state.selectedBackup,
                    onTap: () => cubit.selectBackup(backup.id),
                  );
                },
              ),
            ),
          ),
        const SizedBox(height: 22),
        if (state.restoring case final name?)
          LibraryProgressLine(
            key: const Key('library_restore_progress'),
            barKey: const Key('library_restore_bar'),
            label: l10n.libraryRestoring(name),
          )
        else
          Row(
            children: [
              Expanded(
                child: AppText(
                  restoreLine,
                  key: const Key('library_restore_line'),
                  style: TextStyle(
                    color: state.restoreError == null
                        ? context.stagePalette.muted
                        : context.libraryPalette.failure,
                    fontSize: 22,
                    height: 1.3,
                  ),
                ),
              ),
              const SizedBox(width: 16),
              LibraryButton(
                key: const Key('library_restore'),
                look: LibraryButtonLook.primary,
                label: l10n.libraryRestore,
                fontSize: 23,
                padding: 26,
                onTap: state.selectedBackup == null
                    ? null
                    : () => unawaited(cubit.restore()),
              ),
            ],
          ),
      ],
    );
  }
}

/// A chip per drive, for whose backups show when two are in.
class LibraryBackupDrives extends StatelessWidget {
  /// Creates the chips of [drives], [shown] being down.
  const new({required this.drives, required this.shown, super.key});

  /// The readable drives.
  final List<RemovableVolume> drives;

  /// The one whose backups show ([RemovableVolume.generation]).
  final int? shown;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<LibraryCubit>();
    return SizedBox(
      height: LibraryChip.height,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: drives.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (context, i) => LibraryChip(
          key: Key('library_backups_drive_${drives[i].generation}'),
          label: libraryDriveName(context.l10n, drives[i].label),
          selected: drives[i].generation == shown,
          onTap: () => cubit.showBackupsOn(drives[i].generation),
        ),
      ),
    );
  }
}

/// One backup's row, at least 88 high: its name in 26/700 and `14 Dec ·
/// 5 tracks · 3 FX` under it. The chosen one is edged in ink on a
/// lighter fill.
class LibraryBackupRow extends StatelessWidget {
  /// Creates the row for [backup].
  const new({
    required this.backup,
    required this.selected,
    required this.onTap,
    super.key,
  });

  /// The backup, read like a catalog row.
  final SessionSummary backup;

  /// Whether `Restore to Library` would restore it.
  final bool selected;

  /// Selects it.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // A backup with no date leaves its date out.
    final meta = [
      backupDateLabel(context, backup.modifiedAt),
      l10n.libraryTrackCount(backup.trackCount),
      l10n.libraryBackupFx(backup.fxCount),
    ].where((part) => part.isNotEmpty).join(' · ');
    final reduced = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      button: true,
      selected: selected,
      label: backup.name,
      value: meta,
      excludeSemantics: true,
      child: LoopFocusable(
        radius: 14,
        onActivate: onTap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: reduced
                ? Duration.zero
                : const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            constraints: const BoxConstraints(minHeight: 88),
            padding: EdgeInsets.symmetric(
              horizontal: selected ? 23 : 24,
              vertical: selected ? 9 : 10,
            ),
            decoration: BoxDecoration(
              color: selected
                  ? context.stagePalette.toast
                  : context.stagePalette.sheet,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected
                    ? context.stagePalette.ink
                    : context.stagePalette.edge,
                width: selected ? 3 : 2,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                AppText(
                  backup.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.stagePalette.ink,
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                    height: 1.2,
                  ),
                ),
                AppText(
                  meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.stagePalette.muted,
                    fontSize: 20,
                    height: 1.2,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// When a backup was made: `Backed up today, 23:04`, then `Yesterday`, then
/// the short date; empty when unknown. [now] is the clock (the app's clock
/// when omitted).
String backupDateLabel(BuildContext context, DateTime? at, {DateTime? now}) {
  if (at == null) return '';
  final l10n = context.l10n;
  final time = now ?? clock.now();
  final today = DateTime(time.year, time.month, time.day);
  final day = DateTime(at.year, at.month, at.day);
  if (day == today) return l10n.libraryBackedUpToday(libraryClockTime(at));
  if (day == today.subtract(const Duration(days: 1))) {
    return l10n.librarySavedYesterday;
  }
  return libraryShortDate(context, at);
}

/// The section without a drive: nothing on a drive can be shown.
class LibraryConnectUsb extends StatelessWidget {
  /// Creates the no-drive notice.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LibraryBackupNotice(
      key: const Key('library_connect_usb'),
      title: l10n.libraryConnectUsb,
      body: l10n.libraryConnectUsbBody,
    );
  }
}

/// The section with a drive that is there but cannot be read: an
/// unsupported filesystem or a failed mount (#1177's states), worded as the
/// storage service words it.
class LibraryUnusableUsb extends StatelessWidget {
  /// Creates the notice for [volume].
  const new({required this.volume, super.key});

  /// The drive that cannot be read.
  final RemovableVolume volume;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LibraryBackupNotice(
      key: const Key('library_unusable_usb'),
      title: l10n.libraryUsbUnusable,
      body: volume.status == RemovableVolumeStatus.unsupported
          ? l10n.libraryUsbUnsupported(volume.fsType)
          : l10n.libraryUsbMountFailed,
    );
  }
}

/// The section's heading and one line when it has no backups to show.
class LibraryBackupNotice extends StatelessWidget {
  /// Creates the notice.
  const new({required this.title, required this.body, super.key});

  /// The heading.
  final String title;

  /// The line under it.
  final String body;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 14,
    children: [
      AppText(
        title,
        style: TextStyle(
          color: context.stagePalette.ink,
          fontSize: 26,
          fontWeight: FontWeight.w700,
          height: 1.2,
        ),
      ),
      AppText(
        body,
        style: TextStyle(
          color: context.stagePalette.muted,
          fontSize: 22,
          height: 1.4,
        ),
      ),
    ],
  );
}
