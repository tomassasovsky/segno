import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/library/view/library_glyphs.dart';
import 'package:segno/library/view/library_manage.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/session/session.dart';
import 'package:segno/theme/theme.dart';
import 'package:session_repository/session_repository.dart';

/// The Sessions list (SEG-235, `Library`): 1040 wide beside the selected
/// session, ruled off on its right. The folder chips, when the catalog has
/// folders, then the column headings and the rows.
class LibrarySessionList extends StatelessWidget {
  /// Creates the Sessions list.
  const new({super.key});

  /// The list's width on the board.
  static const double width = 1040;

  @override
  Widget build(BuildContext context) {
    final hasFolders = context.select<SessionCubit, bool>(
      (c) => c.state.folders.isNotEmpty,
    );
    return Container(
      width: width,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      decoration: const BoxDecoration(
        border: Border(
          right: BorderSide(color: StagePalette.bandRule, width: 2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The board draws a catalog with no folders; a catalog with some
          // keeps its chips over the headings.
          if (hasFolders) ...[
            const LibraryFolderChips(),
            const SizedBox(height: 8),
          ],
          const LibrarySessionHeadings(),
          const SizedBox(height: 8),
          const Expanded(child: LibrarySessionRows()),
        ],
      ),
    );
  }
}

/// The Sessions list's grid: the name takes what the three figure columns
/// (120, 120 and 200) leave, 16 apart, 20 in from each end.
class LibrarySessionGrid extends StatelessWidget {
  /// Creates a row of the grid with its four cells.
  const new({
    required this.name,
    required this.tempo,
    required this.tracks,
    required this.saved,
    super.key,
  });

  /// The name cell.
  final Widget name;

  /// The tempo cell.
  final Widget tempo;

  /// The track count cell.
  final Widget tracks;

  /// The last-save cell.
  final Widget saved;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 20),
    child: Row(
      children: [
        Expanded(child: name),
        const SizedBox(width: 16),
        SizedBox(width: 120, child: tempo),
        const SizedBox(width: 16),
        SizedBox(width: 120, child: tracks),
        const SizedBox(width: 16),
        SizedBox(width: 200, child: saved),
      ],
    ),
  );
}

/// The column headings: Name, Tempo, Tracks, Saved in 18/700.
class LibrarySessionHeadings extends StatelessWidget {
  /// Creates the headings.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    const style = TextStyle(
      color: LibraryPalette.label,
      fontSize: 18,
      fontWeight: FontWeight.w700,
      height: 1.2,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: LibrarySessionGrid(
        name: AppText(l10n.libraryColumnName, style: style),
        tempo: AppText(l10n.libraryColumnTempo, style: style),
        tracks: AppText(l10n.libraryColumnTracks, style: style),
        saved: AppText(l10n.libraryColumnSaved, style: style),
      ),
    );
  }
}

/// The header's `Search sessions` box, 520 x 64. The console has no keys,
/// so a tap opens the on-screen keyboard sheet; an empty answer clears the
/// search.
class LibrarySearchField extends StatelessWidget {
  /// Creates the search field.
  const new({super.key});

  Future<void> _edit(BuildContext context, String query) async {
    final cubit = context.read<LibraryCubit>();
    final l10n = context.l10n;
    final answer = await showConsoleRenameSheet(
      context,
      title: l10n.librarySearchSessions,
      subtitle: l10n.librarySearchSessions,
      current: query,
      fieldLabel: l10n.librarySearchSessions,
      allowEmpty: true,
    );
    if (answer != null) cubit.search(answer.trim());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final query = context.select<LibraryCubit, String>((c) => c.state.query);
    final placeholder = query.isEmpty;
    return Semantics(
      textField: true,
      label: l10n.librarySearchSessions,
      value: placeholder ? null : query,
      excludeSemantics: true,
      child: LoopFocusable(
        key: const Key('library_search'),
        radius: 12,
        onActivate: () => unawaited(_edit(context, query)),
        child: Material(
          color: StagePalette.sheet,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: StagePalette.edge, width: 2),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            canRequestFocus: false,
            onTap: () => unawaited(_edit(context, query)),
            child: SizedBox(
              width: 520,
              height: 64,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: Row(
                  children: [
                    const LibraryGlyphView(
                      glyph: LibraryGlyph.search,
                      color: LibraryPalette.label,
                      size: 24,
                      stroke: 2.4,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: AppText(
                        placeholder ? l10n.librarySearchSessions : query,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: placeholder
                              ? LibraryPalette.label
                              : StagePalette.ink,
                          fontSize: 22,
                          height: 1,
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
      height: 56,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          spacing: 8,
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

/// One folder chip: 56 tall, as wide as its label, drawn like a row and
/// sky-edged when it is the filter.
class LibraryChip extends StatelessWidget {
  /// Creates a [LibraryChip].
  const new({
    required this.label,
    required this.selected,
    required this.onTap,
    this.onLongPress,
    super.key,
  });

  /// The folder's name.
  final String label;

  /// Whether this chip is the filter.
  final bool selected;

  /// Makes this chip the filter.
  final VoidCallback onTap;

  /// Opens the folder's options; null for `All` and `Unfiled`.
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    label: label,
    excludeSemantics: true,
    child: LoopFocusable(
      radius: 12,
      onActivate: onTap,
      child: Material(
        color: selected ? LibraryPalette.selectedFill : StagePalette.sheet,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected
                ? LibraryPalette.selectedEdge
                : StagePalette.bandRule,
            width: 2,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          canRequestFocus: false,
          onTap: onTap,
          onLongPress: onLongPress,
          child: SizedBox(
            height: 56,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Center(
                widthFactor: 1,
                child: AppText(
                  label,
                  style: const TextStyle(
                    color: StagePalette.ink,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    height: 1,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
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
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 28, 20, 0),
        child: AppText(
          session.sessions.isEmpty
              ? l10n.libraryNoSessions
              : l10n.libraryNoMatches,
          key: const Key('library_rows_empty'),
          style: const TextStyle(
            color: StagePalette.muted,
            fontSize: 22,
            height: 1.2,
          ),
        ),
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
/// it never loads it. The selected row is filled dark sky and edged in sky,
/// and eases into and out of that in 160 ms.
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
    const figure = TextStyle(
      color: LibraryPalette.figure,
      fontSize: 24,
      height: 1.2,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    final reduced = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      button: true,
      selected: selected,
      label: summary.name,
      value: [
        if (current) l10n.libraryLoaded,
        if (summary.tempoBpm > 0) l10n.libraryTempo(tempo),
        l10n.libraryTrackCount(summary.trackCount),
        saved,
      ].join(', '),
      excludeSemantics: true,
      child: LoopFocusable(
        radius: 12,
        onActivate: onTap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: reduced
                ? Duration.zero
                : const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            height: 84,
            decoration: BoxDecoration(
              color: selected
                  ? LibraryPalette.selectedFill
                  : StagePalette.sheet,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected
                    ? LibraryPalette.selectedEdge
                    : StagePalette.bandRule,
                width: 2,
              ),
            ),
            child: LibrarySessionGrid(
              name: Row(
                children: [
                  Flexible(
                    child: AppText(
                      summary.name,
                      key: const Key('library_row_name'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: StagePalette.ink,
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                      ),
                    ),
                  ),
                  if (current) ...[
                    const SizedBox(width: 12),
                    const LibraryLoadedChip(),
                  ],
                ],
              ),
              tempo: AppText(tempo, maxLines: 1, style: figure),
              tracks: AppText(
                '${summary.trackCount}',
                maxLines: 1,
                style: figure,
              ),
              saved: AppText(
                saved,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: StagePalette.muted,
                  fontSize: 24,
                  height: 1.2,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The `LOADED` chip on the open session's row: 16/800, outlined.
class LibraryLoadedChip extends StatelessWidget {
  /// Creates the chip.
  const new({super.key});

  @override
  Widget build(BuildContext context) => DecoratedBox(
    key: const Key('library_row_loaded'),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: LibraryPalette.chipEdge, width: 2),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: AppText(
        context.l10n.libraryLoaded,
        style: const TextStyle(
          color: LibraryPalette.figure,
          fontSize: 16,
          fontWeight: FontWeight.w800,
          height: 1.2,
        ),
      ),
    ),
  );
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
  final today = DateTime(time.year, time.month, time.day);
  final day = DateTime(at.year, at.month, at.day);
  if (day == today) return l10n.librarySavedTodayAt(libraryClockTime(at));
  if (day == today.subtract(const Duration(days: 1))) {
    return l10n.librarySavedYesterday;
  }
  return libraryShortDate(context, at);
}
