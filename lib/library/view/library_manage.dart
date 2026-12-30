import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/common/options_sheet.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/view/library_backup_view.dart';
import 'package:segno/session/session.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:session_repository/session_repository.dart';

/// The rows of `More…` under the selected session (SEG-183: one sheet for
/// what the buttons do not show). The board draws Load, Rename, Duplicate
/// and Delete; the session's other actions stay reachable here.
enum LibraryMoreAction {
  /// Write the live rig back to the open session.
  save,

  /// Write the live rig under a new name and make that current.
  saveAs,

  /// Move the selected session to a folder or to Unfiled.
  move,

  /// Keep the selected session off the Sessions pedal function, or put it
  /// back (#1921).
  pedal,

  /// Copy the selected session to the USB drive.
  backUp,

  /// Open the drive's backups, to restore one.
  backups,
}

/// Opens `More…` for [summary], the selected session, and runs the chosen
/// action.
///
/// Save and Save as act on the live rig whichever session is selected
/// (plan D5); on another session's sheet they say whose. Move, the pedal
/// and Back up act on [summary].
Future<void> showLibraryMore(
  BuildContext context,
  SessionSummary summary,
) async {
  final l10n = context.l10n;
  final session = context.read<SessionCubit>();
  final isCurrent = summary.id == session.state.currentSessionId;
  final hidden = session.state.hiddenFromFace.contains(summary.id);
  final open = session.state.currentSessionName ?? l10n.libraryCurrentLoop;
  final choice = await showOptionsSheet(
    context,
    title: summary.name,
    options: [
      SheetOption(
        id: LibraryMoreAction.save.name,
        label: isCurrent ? l10n.sessionSave : l10n.libraryManageSaveOpen(open),
      ),
      SheetOption(
        id: LibraryMoreAction.saveAs.name,
        label: isCurrent
            ? l10n.sessionSaveAs
            : l10n.libraryManageSaveOpenAs(open),
      ),
      SheetOption(
        id: LibraryMoreAction.move.name,
        label: l10n.libraryMoveToFolder,
      ),
      SheetOption(
        id: LibraryMoreAction.pedal.name,
        label: hidden ? l10n.libraryShowOnPedal : l10n.libraryHideFromPedal,
      ),
      SheetOption(id: LibraryMoreAction.backUp.name, label: l10n.libraryBackUp),
      SheetOption(
        id: LibraryMoreAction.backups.name,
        label: l10n.libraryBackupsOpen,
      ),
    ],
  );
  if (choice == null || !context.mounted) return;
  switch (LibraryMoreAction.values.byName(choice)) {
    case LibraryMoreAction.save:
      await session.save();
    case LibraryMoreAction.saveAs:
      await saveOpenSessionAs(context);
    case LibraryMoreAction.move:
      await _move(context, summary);
    case LibraryMoreAction.pedal:
      await session.setShownOnFace(summary.id, shown: hidden);
    case LibraryMoreAction.backUp:
      await backUpLibrarySession(context, summary);
    case LibraryMoreAction.backups:
      await openLibraryBackups(context);
  }
}

/// `Save as…`: asks for a name and saves the live rig as a new session under
/// it. [onRefused] is told when the sheet has answered a refusal.
Future<void> saveOpenSessionAs(
  BuildContext context, {
  VoidCallback? onRefused,
}) => _nameSession(
  context,
  subtitle: context.l10n.sessionNewTitle,
  initial: '',
  run: context.read<SessionCubit>().saveAs,
  onRefused: onRefused,
);

/// `Rename` for the open session. One that is not on disk yet has nothing to
/// rename: the name saves it. [onRefused] is told when the sheet has answered
/// a refusal.
Future<void> renameOpenSession(
  BuildContext context, {
  VoidCallback? onRefused,
}) {
  final session = context.read<SessionCubit>();
  final state = session.state;
  final saved = state.sessions
      .where((summary) => summary.id == state.currentSessionId)
      .firstOrNull;
  if (saved != null) {
    return renameLibrarySession(context, saved, onRefused: onRefused);
  }
  return _nameSession(
    context,
    subtitle: context.l10n.sessionRenameTitle,
    initial: state.currentSessionName ?? '',
    run: session.saveAs,
    onRefused: onRefused,
  );
}

/// `Rename`: names [summary] again on the keyboard sheet; it may keep its
/// own name.
Future<void> renameLibrarySession(
  BuildContext context,
  SessionSummary summary, {
  VoidCallback? onRefused,
}) => _nameSession(
  context,
  subtitle: context.l10n.sessionRenameTitle,
  initial: summary.name,
  own: summary.name,
  onRefused: onRefused,
  run: (name) => context.read<SessionCubit>().renameSession(summary.id, name),
);

/// `Duplicate`: copies [summary] under a new name, starting from
/// `<name> copy` (SEG-183).
Future<void> duplicateLibrarySession(
  BuildContext context,
  SessionSummary summary,
) {
  final session = context.read<SessionCubit>();
  return _nameSession(
    context,
    subtitle: context.l10n.sessionDuplicateTitle,
    initial: context.l10n.sessionDuplicateName(summary.name),
    run: (name) => session.duplicateSession(summary.id, name),
  );
}

/// `Delete…`: asks first, then deletes [summary]. The open session is never
/// offered (plan D6), and the cubit refuses it as well.
Future<void> deleteLibrarySession(
  BuildContext context,
  SessionSummary summary,
) async {
  final l10n = context.l10n;
  final session = context.read<SessionCubit>();
  final confirmed = await showConfirmSheet(
    context,
    title: l10n.sessionDeleteConfirmTitle(summary.name),
    body: l10n.sessionDeleteConfirmBody,
    confirmLabel: l10n.sessionDelete,
    destructive: true,
  );
  if (confirmed) await session.deleteSession(summary.id);
}

/// Asks for a session name on the keyboard sheet (pen 19/04) and runs [run]
/// with it. A name that sanitizes to nothing, or that another session
/// carries exactly, is answered in the sheet before anything runs; a
/// refusal from the cubit is answered there too, and the sheet stays open.
/// [own] is the name the session already has, which a rename may keep.
/// [onRefused] is told only while the sheet is open to say it: closed before
/// the answer, it leaves the refusal to whoever else says it.
Future<void> _nameSession(
  BuildContext context, {
  required String subtitle,
  required String initial,
  required Future<void> Function(String name) run,
  String? own,
  VoidCallback? onRefused,
}) async {
  final l10n = context.l10n;
  final session = context.read<SessionCubit>();
  final storage = context.read<StorageCubit>();
  var open = true;
  await showConsoleRenameSheet(
    context,
    title: l10n.sessionNameHint,
    subtitle: subtitle,
    current: initial,
    fieldLabel: l10n.sessionNameHint,
    onSave: (raw) async {
      final slug = sessionSlug(raw);
      if (slug == null) return l10n.sessionNameInvalid;
      if (slug != own && session.state.sessions.any((s) => s.name == slug)) {
        return l10n.sessionNameDuplicate(slug);
      }
      await run(raw);
      final result = session.state;
      // Internal's space is read on occasions only: read it as a save fails,
      // for what the sheet says about it.
      if (result.error == SessionError.saveFailed) await storage.refresh();
      final refusal = _refusalOf(
        l10n,
        result,
        taken: l10n.sessionNameDuplicate(slug),
        lowInternalSpace: storage.state.lowInternalSpace,
      );
      if (refusal != null && open) onRefused?.call();
      return refusal;
    },
  );
  open = false;
}

/// Asks for a folder name and creates it, then runs [then] with the
/// folder's name when the folder was made.
Future<void> promptNewFolder(
  BuildContext context, {
  Future<void> Function(String folder)? then,
}) async {
  final l10n = context.l10n;
  final session = context.read<SessionCubit>();
  await showConsoleRenameSheet(
    context,
    title: l10n.libraryFolderName,
    subtitle: l10n.libraryNewFolder,
    current: '',
    fieldLabel: l10n.libraryFolderName,
    onSave: (raw) async {
      final slug = sessionSlug(raw);
      if (slug == null || isMintedSessionId(slug)) {
        return l10n.sessionNameInvalid;
      }
      if (session.state.folders.contains(slug)) {
        return l10n.libraryFolderNameTaken(slug);
      }
      await session.createFolder(raw);
      final refusal = _refusalOf(
        l10n,
        session.state,
        taken: l10n.libraryFolderNameTaken(slug),
      );
      if (refusal == null && then != null) await then(slug);
      return refusal;
    },
  );
}

/// Move to folder: `Unfiled`, every folder, and `New folder…`, with where
/// the session already is disabled.
Future<void> _move(BuildContext context, SessionSummary summary) async {
  final l10n = context.l10n;
  final session = context.read<SessionCubit>();
  const unfiled = '\u0000unfiled';
  const create = '\u0000new';
  final choice = await showOptionsSheet(
    context,
    title: l10n.libraryMoveTitle,
    name: summary.name,
    options: [
      SheetOption(
        id: unfiled,
        label: l10n.libraryFolderUnfiled,
        enabled: summary.folder != null,
      ),
      for (final folder in session.state.folders)
        SheetOption(
          id: folder,
          label: folder,
          enabled: folder != summary.folder,
        ),
      SheetOption(id: create, label: l10n.libraryNewFolderOption),
    ],
  );
  if (choice == null || !context.mounted) return;
  switch (choice) {
    case unfiled:
      await session.moveSession(summary.id);
    case create:
      await promptNewFolder(
        context,
        then: (folder) => session.moveSession(summary.id, folder: folder),
      );
    default:
      await session.moveSession(summary.id, folder: choice);
  }
}

/// What the Library says about a failed save: that nothing was changed, and
/// with [lowInternalSpace] that Internal is nearly full (SEG-174).
String librarySaveFailedText(
  AppLocalizations l10n, {
  required bool lowInternalSpace,
}) => lowInternalSpace
    ? '${l10n.librarySaveFailed} ${l10n.storageLowInternal}'
    : l10n.librarySaveFailed;

/// The sheet's answer to the action that just ran: null when it succeeded,
/// [taken] for a name collision, else the Library's failure line, which says
/// with [lowInternalSpace] that Internal is nearly full.
String? _refusalOf(
  AppLocalizations l10n,
  SessionState state, {
  required String taken,
  bool lowInternalSpace = false,
}) {
  if (state.status != SessionStatus.failure) return null;
  return switch (state.error) {
    SessionError.nameCollision || SessionError.folderNameCollision => taken,
    SessionError.saveFailed => librarySaveFailedText(
      l10n,
      lowInternalSpace: lowInternalSpace,
    ),
    _ => l10n.libraryActionFailed,
  };
}

/// A folder chip's options (a long press): `Rename folder`, and `Delete
/// folder` while no session is filed in it. The pen draws neither; plan D2
/// keeps a folder until it is deleted.
Future<void> showFolderManage(BuildContext context, String folder) async {
  final l10n = context.l10n;
  final session = context.read<SessionCubit>();
  final empty = !session.state.sessions.any((s) => s.folder == folder);
  final choice = await showOptionsSheet(
    context,
    title: folder,
    options: [
      SheetOption(id: 'rename', label: l10n.libraryRenameFolder),
      SheetOption(
        id: 'delete',
        label: l10n.libraryDeleteFolder,
        enabled: empty,
        destructive: true,
      ),
    ],
  );
  if (choice == null || !context.mounted) return;
  if (choice == 'delete') {
    final confirmed = await showConfirmSheet(
      context,
      title: l10n.libraryDeleteFolderTitle(folder),
      body: l10n.libraryDeleteFolderBody,
      confirmLabel: l10n.libraryDeleteFolder,
      destructive: true,
    );
    if (confirmed) await session.deleteFolder(folder);
    return;
  }
  await showConsoleRenameSheet(
    context,
    title: l10n.libraryFolderName,
    subtitle: l10n.libraryRenameFolder,
    current: folder,
    fieldLabel: l10n.libraryFolderName,
    onSave: (raw) async {
      final slug = sessionSlug(raw);
      if (slug == null || isMintedSessionId(slug)) {
        return l10n.sessionNameInvalid;
      }
      if (slug == folder) return null;
      if (session.state.folders.contains(slug)) {
        return l10n.libraryFolderNameTaken(slug);
      }
      await session.renameFolder(folder, raw);
      return _refusalOf(
        l10n,
        session.state,
        taken: l10n.libraryFolderNameTaken(slug),
      );
    },
  );
}
