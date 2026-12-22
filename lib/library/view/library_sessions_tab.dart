import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/library/view/library_list.dart';
import 'package:segno/library/view/library_manage.dart';
import 'package:segno/session/session.dart';
import 'package:session_repository/session_repository.dart';

/// The Sessions list (SEG-235, `Library`): 1040 wide beside the selected
/// session, ruled off on its right. The folder chips, when the catalog has
/// folders, then the column headings and the rows.
class LibrarySessionList extends StatelessWidget {
  /// Creates the Sessions list.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final hasFolders = context.select<SessionCubit, bool>(
      (c) => c.state.folders.isNotEmpty,
    );
    return LibraryListFrame(
      // The board draws a catalog with no folders; a catalog with some
      // keeps its chips over the headings.
      chips: hasFolders ? const LibraryFolderChips() : null,
      headings: const LibrarySessionHeadings(),
      rows: const LibrarySessionRows(),
    );
  }
}

/// The column headings: Name, Tempo, Tracks, Saved in 18/700.
class LibrarySessionHeadings extends StatelessWidget {
  /// Creates the headings.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LibraryListHeadings(
      name: l10n.libraryColumnName,
      columns: [
        (120, l10n.libraryColumnTempo),
        (120, l10n.libraryColumnTracks),
        (200, l10n.libraryColumnSaved),
      ],
    );
  }
}

/// The folder chips, drawn only when the catalog has folders: `All`,
/// `Unfiled`, then each folder. A folder's chip opens its options on a
/// long press.
class LibraryFolderChips extends StatelessWidget {
  /// Creates the folder chips.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<LibraryCubit>();
    final filter = context.select<LibraryCubit, LibraryFolderFilter>(
      (c) => c.state.folderFilter,
    );
    final folders = context.select<SessionCubit, List<String>>(
      (c) => c.state.folders,
    );
    final chips = <(Key, String, LibraryFolderFilter)>[
      (
        const Key('library_folder_all'),
        l10n.libraryFolderAll,
        const AllSessions(),
      ),
      (
        const Key('library_folder_unfiled'),
        l10n.libraryFolderUnfiled,
        const UnfiledSessions(),
      ),
      for (final folder in folders)
        (Key('library_folder_$folder'), folder, FolderSessions(folder)),
    ];
    return SizedBox(
      height: LibraryChip.height,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          spacing: 10,
          children: [
            for (final (key, label, value) in chips)
              LibraryChip(
                key: key,
                label: label,
                selected: value == filter,
                onTap: () => cubit.filterFolder(value),
                onLongPress: switch (value) {
                  FolderSessions(:final folder) => () => unawaited(
                    showFolderManage(context, folder),
                  ),
                  _ => null,
                },
              ),
          ],
        ),
      ),
    );
  }
}

/// The rows that pass the search and the folder chip: the open session
/// first, then newest save first; or a line saying why there are none.
class LibrarySessionRows extends StatelessWidget {
  /// Creates the session rows.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final library = context.select<LibraryCubit, LibraryState>(
      (c) => c.state.withoutListen,
    );
    final session = context.watch<SessionCubit>().state;
    final current = session.currentSessionId;
    final filtered = library.filter(session.sessions);
    final rows = [
      ...filtered.where((s) => s.id == current),
      ...filtered.where((s) => s.id != current),
    ];
    if (rows.isEmpty) {
      return LibraryListNotice(
        session.sessions.isEmpty
            ? l10n.libraryNoSessions
            : l10n.libraryNoMatches,
        textKey: const Key('library_rows_empty'),
      );
    }
    final cubit = context.read<LibraryCubit>();
    return ListView.builder(
      key: const Key('library_rows'),
      padding: EdgeInsets.zero,
      itemExtent: 92,
      itemCount: rows.length,
      itemBuilder: (context, i) {
        final summary = rows[i];
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: LibrarySessionRow(
            key: Key('library_row_${summary.id}'),
            summary: summary,
            current: summary.id == current,
            selected: summary.id == library.selectedId,
            onTap: () => unawaited(cubit.select(summary.id)),
          ),
        );
      },
    );
  }
}

/// One saved session's 84-high row: its name (with `LOADED` on the open
/// session), tempo, track count and when it was saved. A tap selects it;
/// it never loads it.
class LibrarySessionRow extends StatelessWidget {
  /// Creates a [LibrarySessionRow].
  const new({
    required this.summary,
    required this.current,
    required this.selected,
    required this.onTap,
    super.key,
  });

  /// The catalog entry.
  final SessionSummary summary;

  /// Whether it is the session open on the stage.
  final bool current;

  /// Whether it is the one shown beside the list.
  final bool selected;

  /// Selects it.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tempo = summary.tempoBpm > 0
        ? libraryBpm(summary.tempoBpm)
        : l10n.libraryNoTempo;
    final saved = savedColumnLabel(context, summary.modifiedAt);
    return LibraryListRow(
      name: summary.name,
      tag: current ? l10n.libraryLoaded : null,
      selected: selected,
      onTap: onTap,
      value: [
        if (current) l10n.libraryLoaded,
        if (summary.tempoBpm > 0) l10n.libraryTempo(tempo),
        l10n.libraryTrackCount(summary.trackCount),
        saved,
      ].join(', '),
      columns: [
        (120, LibraryFigure(tempo)),
        (120, LibraryFigure('${summary.trackCount}')),
        (200, LibraryWhen(saved)),
      ],
    );
  }
}

/// `84`, or `84.5` for a tempo with a fraction.
String libraryBpm(double bpm) => bpm == bpm.roundToDouble()
    ? bpm.round().toString()
    : bpm.toStringAsFixed(1);

/// `21:40`.
String libraryClockTime(DateTime at) =>
    '${at.hour.toString().padLeft(2, '0')}:'
    '${at.minute.toString().padLeft(2, '0')}';

/// `14 Dec`, in the app's language.
String libraryShortDate(BuildContext context, DateTime at) =>
    DateFormat('d MMM', Localizations.localeOf(context).toString()).format(at);

/// The Saved column (the board's `2 min ago`, `Yesterday`, `14 Dec`):
/// minutes within the hour, then `Today, 21:40`, `Yesterday`, then the
/// short date. Empty when the date is unknown. [now] is the clock (the
/// app's clock when omitted).
String savedColumnLabel(BuildContext context, DateTime? at, {DateTime? now}) {
  if (at == null) return '';
  final l10n = context.l10n;
  final time = now ?? clock.now();
  final ago = time.difference(at);
  if (!ago.isNegative && ago.inMinutes < 60) {
    return l10n.librarySavedMinutesAgo(ago.inMinutes < 1 ? 1 : ago.inMinutes);
  }
  return dayColumnLabel(context, at, now: time);
}

/// A list's day: `Today, 21:40`, `Yesterday`, then the short date. Empty
/// when the date is unknown. [now] is the clock (the app's clock when
/// omitted).
String dayColumnLabel(BuildContext context, DateTime? at, {DateTime? now}) {
  if (at == null) return '';
  final l10n = context.l10n;
  final time = now ?? clock.now();
  final today = DateTime(time.year, time.month, time.day);
  final day = DateTime(at.year, at.month, at.day);
  if (day == today) return l10n.librarySavedTodayAt(libraryClockTime(at));
  if (day == today.subtract(const Duration(days: 1))) {
    return l10n.librarySavedYesterday;
  }
  return libraryShortDate(context, at);
}
