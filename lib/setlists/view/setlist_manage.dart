import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/common/options_sheet.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/view/library_preview_card.dart';
import 'package:segno/setlists/cubit/setlist_selection_cubit.dart';
import 'package:segno/setlists/cubit/setlists_cubit.dart';
import 'package:session_repository/session_repository.dart';

/// `+ New setlist`: asks for a name on the keyboard sheet, makes an empty
/// setlist and shows it.
Future<void> makeSetlist(BuildContext context) {
  final setlists = context.read<SetlistsCubit>();
  final selection = context.read<SetlistSelectionCubit>();
  return _nameSetlist(
    context,
    title: context.l10n.setlistNewTitle,
    initial: '',
    run: (name) async {
      await setlists.create(name);
      if (setlists.state.saveFailed || selection.isClosed) return;
      selection.pickSetlist(setlists.state.setlists.last.id);
    },
  );
}

/// `More…`: Rename, Duplicate and Delete for [setlist].
Future<void> showSetlistMore(BuildContext context, Setlist setlist) async {
  final l10n = context.l10n;
  final setlists = context.read<SetlistsCubit>();
  final selection = context.read<SetlistSelectionCubit>();
  final choice = await showOptionsSheet(
    context,
    title: setlist.name,
    options: [
      SheetOption(id: 'rename', label: l10n.setlistRename),
      SheetOption(id: 'duplicate', label: l10n.setlistDuplicate),
      SheetOption(id: 'delete', label: l10n.setlistDelete),
    ],
  );
  if (choice == null || !context.mounted) return;
  switch (choice) {
    case 'rename':
      await _nameSetlist(
        context,
        title: l10n.setlistName,
        initial: setlist.name,
        run: (name) => setlists.rename(setlist.id, name),
      );
    case 'duplicate':
      final taken = {for (final other in setlists.state.setlists) other.name};
      final base = l10n.sessionDuplicateName(setlist.name);
      var name = base;
      for (var n = 2; taken.contains(name); n++) {
        name = '$base $n';
      }
      await setlists.duplicate(setlist.id, name);
      if (setlists.state.saveFailed || selection.isClosed) return;
      selection.pickSetlist(setlists.state.setlists.last.id);
    case 'delete':
      final confirmed = await showConfirmSheet(
        context,
        title: l10n.setlistDeleteTitle(setlist.name),
        body: l10n.setlistDeleteBody,
        confirmLabel: l10n.setlistDeleteConfirm,
        destructive: true,
      );
      if (confirmed) await setlists.delete(setlist.id);
  }
}

/// Opens [song] of [setlist], and starts the set with it when that setlist is
/// not the one being played. Asks first while a loop plays, as an Open does.
Future<void> openSetlistSong(
  BuildContext context,
  Setlist setlist,
  SessionSummary song,
) async {
  final setlists = context.read<SetlistsCubit>();
  if (!await confirmOpenOver(context, song.name)) return;
  if (setlists.state.playing?.id == setlist.id) {
    setlists.goTo(song.id);
  } else {
    setlists.start(setlist.id, song: song.id);
  }
}

/// Asks for a setlist's name on the keyboard sheet and runs [run] with it. The
/// name also names the folder its loops are saved in, so it is held to what a
/// folder can be called.
Future<void> _nameSetlist(
  BuildContext context, {
  required String title,
  required String initial,
  required Future<void> Function(String name) run,
}) async {
  final l10n = context.l10n;
  final setlists = context.read<SetlistsCubit>();
  await showConsoleRenameSheet(
    context,
    title: title,
    current: initial,
    fieldLabel: l10n.setlistName,
    onSave: (raw) async {
      final name = sessionSlug(raw);
      if (name == null || isMintedSessionId(name)) {
        return l10n.sessionNameInvalid;
      }
      if (name == initial) return null;
      if (setlists.state.setlists.any((other) => other.name == name)) {
        return l10n.setlistNameTaken(name);
      }
      await run(name);
      return setlists.state.saveFailed ? l10n.libraryActionFailed : null;
    },
  );
}
