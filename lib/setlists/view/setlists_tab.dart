import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/sheet_scroll_fade.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/library/view/library_glyphs.dart';
import 'package:segno/library/view/library_list.dart';
import 'package:segno/library/view/library_preview_card.dart';
import 'package:segno/library/view/library_sessions_tab.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/looper/view/looper_mode_change.dart';
import 'package:segno/looper/view/sound/sound_kit.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/session/session.dart';
import 'package:segno/setlists/cubit/setlist_selection_cubit.dart';
import 'package:segno/setlists/cubit/setlists_cubit.dart';
import 'package:segno/setlists/view/add_songs_sheet.dart';
import 'package:segno/setlists/view/setlist_manage.dart';
import 'package:segno/theme/theme.dart';
import 'package:session_repository/session_repository.dart';

/// The Library's Setlists section (SEG-309): the songs of a setlist in the
/// order they are played, and beside them the song picked. With no setlist
/// yet, the way to the first one.
class SetlistsTab extends StatelessWidget {
  /// Creates the section.
  const new({this.failure, super.key});

  /// Why the last action failed, over the song's buttons.
  final Widget? failure;

  @override
  Widget build(BuildContext context) {
    final saved = context.select<SetlistsCubit, SavedSetlists>(
      (cubit) => cubit.state.saved,
    );
    final selection = context.watch<SetlistSelectionCubit>().state;
    final setlist = selection.shownSetlist(saved);
    if (setlist == null) return const _FirstSetlist();
    final song = selection.shownSong(saved);
    final summary = context.select<SessionCubit, SessionSummary?>(
      (cubit) => cubit.state.sessions
          .where((session) => session.id == song?.session)
          .firstOrNull,
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SetlistSide(setlist: setlist, song: song?.session),
        Expanded(
          child: song == null || summary == null
              ? const SizedBox.shrink()
              : _SongSide(
                  setlist: setlist,
                  song: song,
                  summary: summary,
                  failure: failure,
                ),
        ),
      ],
    );
  }
}

/// The header's end in this section: `Start setlist`, or `Song 2 of 5` and
/// `End setlist` while the setlist shown is played. Nothing with no setlist.
class SetlistHeaderActions extends StatelessWidget {
  /// Creates the header's end.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final saved = context.select<SetlistsCubit, SavedSetlists>(
      (cubit) => cubit.state.saved,
    );
    final setlist = context.watch<SetlistSelectionCubit>().state.shownSetlist(
      saved,
    );
    if (setlist == null) return const SizedBox.shrink();
    final playing = saved.playing;
    final running = playing != null && playing.setlist == setlist.id;
    final busy = context.select<SessionCubit, bool>(
      (cubit) => cubit.state.status == SessionStatus.working,
    );
    final first = context.select<SessionCubit, SessionSummary?>(
      (cubit) => cubit.state.sessions
          .where((s) => s.id == setlist.songs.firstOrNull?.session)
          .firstOrNull,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 24,
      children: [
        if (running)
          AppText(
            l10n.setlistProgress(
              setlist.indexOf(playing.song) + 1,
              setlist.songs.length,
            ),
            key: const Key('setlist_progress'),
            style: TextStyle(color: context.stagePalette.muted, fontSize: 23),
          ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 210),
          child: LibraryButton(
            key: const Key('setlist_start'),
            look: running
                ? LibraryButtonLook.secondary
                : LibraryButtonLook.primary,
            label: running ? l10n.setlistEnd : l10n.setlistStart,
            fontSize: 23,
            onTap: running
                ? () => unawaited(context.read<SetlistsCubit>().end())
                : busy || first == null
                ? null
                : () {
                    context.read<SetlistSelectionCubit>().pickSong(
                      setlist.id,
                      first.id,
                    );
                    unawaited(openSetlistSong(context, setlist, first));
                  },
          ),
        ),
      ],
    );
  }
}

/// The section with no setlist yet.
class _FirstSetlist extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Center(
      child: Column(
        key: const Key('setlists_empty'),
        mainAxisSize: MainAxisSize.min,
        children: [
          AppText(
            l10n.setlistEmptyTitle,
            style: TextStyle(
              color: context.stagePalette.ink,
              fontSize: 44,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 24),
          SizedBox(
            width: 760,
            child: AppText(
              l10n.setlistEmptyBody,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: context.stagePalette.muted,
                fontSize: 25,
                height: 1.45,
              ),
            ),
          ),
          const SizedBox(height: 36),
          LibraryButton(
            key: const Key('setlist_new'),
            look: LibraryButtonLook.primary,
            label: l10n.setlistNew,
            fontSize: 23,
            onTap: () => unawaited(makeSetlist(context)),
          ),
        ],
      ),
    );
  }
}

/// The left side: the setlists as chips, and the songs of the one shown.
class _SetlistSide extends StatelessWidget {
  const new({required this.setlist, required this.song});

  final Setlist setlist;
  final SessionId? song;

  @override
  Widget build(BuildContext context) {
    final failed = context.select<SetlistsCubit, bool>(
      (cubit) => cubit.state.saveFailed,
    );
    return Container(
      width: LibraryListFrame.width,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      decoration: BoxDecoration(
        border: Border(
          right: BorderSide(color: context.stagePalette.bandRule, width: 2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          _SetlistChips(shown: setlist),
          const _SongHeadings(),
          Expanded(
            child: _SongList(setlist: setlist, picked: song),
          ),
          AppText(
            failed
                ? context.l10n.libraryActionFailed
                : context.l10n.setlistNote,
            key: Key(failed ? 'setlist_failure' : 'setlist_note'),
            style: TextStyle(
              color: failed
                  ? context.libraryPalette.failure
                  : context.stagePalette.muted,
              fontSize: 22,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}

class _SetlistChips extends StatelessWidget {
  const new({required this.shown});

  final Setlist shown;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final setlists = context.select<SetlistsCubit, List<Setlist>>(
      (cubit) => cubit.state.setlists,
    );
    return SizedBox(
      height: LibraryChip.height,
      child: Row(
        spacing: 12,
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                spacing: 12,
                children: [
                  for (final setlist in setlists)
                    LibraryChip(
                      key: Key('setlist_chip_${setlist.id}'),
                      label: setlist.name,
                      selected: setlist.id == shown.id,
                      onTap: () => context
                          .read<SetlistSelectionCubit>()
                          .pickSetlist(setlist.id),
                    ),
                  _DashedButton(
                    key: const Key('setlist_new'),
                    label: l10n.setlistNew,
                    height: LibraryChip.height,
                    fontSize: 23,
                    onTap: () => unawaited(makeSetlist(context)),
                  ),
                ],
              ),
            ),
          ),
          LibraryButton(
            key: const Key('setlist_more'),
            label: l10n.libraryMore,
            fontSize: 23,
            padding: 24,
            onTap: () => unawaited(showSetlistMore(context, shown)),
          ),
        ],
      ),
    );
  }
}

/// A button in a dashed outline: what is not there yet.
class _DashedButton extends StatelessWidget {
  const new({
    required this.label,
    required this.height,
    required this.fontSize,
    required this.onTap,
    super.key,
  });

  final String label;
  final double height;
  final double fontSize;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    excludeSemantics: true,
    child: LoopFocusable(
      radius: 12,
      onActivate: onTap,
      child: DashedOutline(
        radius: 12,
        child: Material(
          type: MaterialType.transparency,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            canRequestFocus: false,
            onTap: onTap,
            child: SizedBox(
              height: height,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 26),
                child: Center(
                  widthFactor: 1,
                  child: AppText(
                    label,
                    maxLines: 1,
                    style: TextStyle(
                      color: context.stagePalette.muted,
                      fontSize: fontSize,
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
    ),
  );
}

/// The columns of a song, the handle's place after them.
class _SongGrid extends StatelessWidget {
  const new({
    required this.number,
    required this.name,
    required this.tempo,
    required this.instruments,
  });

  final Widget number;
  final Widget name;
  final Widget tempo;
  final Widget instruments;

  /// The place of the handle at the end.
  static const double handle = 76;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.only(start: 20),
    child: Row(
      children: [
        SizedBox(width: 64, child: number),
        Expanded(child: name),
        SizedBox(width: 110, child: tempo),
        SizedBox(width: 300, child: instruments),
      ],
    ),
  );
}

class _SongHeadings extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final style = TextStyle(
      color: context.libraryPalette.label,
      fontSize: 18,
      fontWeight: FontWeight.w600,
    );
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 2, end: 78),
      child: _SongGrid(
        number: const SizedBox.shrink(),
        name: AppText(l10n.setlistSong, style: style),
        tempo: AppText(l10n.libraryColumnTempo, style: style),
        instruments: AppText(l10n.setlistInstruments, style: style),
      ),
    );
  }
}

/// The songs, dragged into another order by their handles, and `+ Add songs`
/// after the last.
class _SongList extends StatelessWidget {
  const new({required this.setlist, required this.picked});

  final Setlist setlist;
  final SessionId? picked;

  /// Between two rows.
  static const double _gap = 8;

  @override
  Widget build(BuildContext context) {
    final sessions = context.select<SessionCubit, List<SessionSummary>>(
      (cubit) => cubit.state.sessions,
    );
    final playing = context.select<SetlistsCubit, SetlistPosition?>(
      (cubit) => cubit.state.saved.playing,
    );
    final now = playing?.setlist == setlist.id
        ? setlist.indexOf(playing!.song)
        : null;
    final l10n = context.l10n;
    // Its own overlay, so the row being dragged is drawn at the page's scale
    // and stays in the list.
    return ClipRect(
      child: Overlay.wrap(
        child: SheetScrollFade(
          child: CustomScrollView(
            slivers: [
              SliverReorderableList(
                itemCount: setlist.songs.length,
                onReorderItem: (from, to) => unawaited(
                  context.read<SetlistsCubit>().moveSong(
                    setlist.id,
                    setlist.songs[from].session,
                    to,
                  ),
                ),
                itemBuilder: (context, i) {
                  final id = setlist.songs[i].session;
                  final summary = sessions
                      .where((session) => session.id == id)
                      .firstOrNull;
                  return Padding(
                    key: ValueKey(id),
                    padding: const EdgeInsets.only(bottom: _gap),
                    child: _SongRow(
                      index: i,
                      name: summary?.name ?? '',
                      tempo: summary?.tempoBpm ?? 0,
                      instruments: summary?.instruments ?? const [],
                      tag: switch (now) {
                        final now? when i == now => l10n.setlistNow,
                        final now? when i == now + 1 => l10n.setlistNext,
                        _ => null,
                      },
                      picked: id == picked,
                      onTap: () => context
                          .read<SetlistSelectionCubit>()
                          .pickSong(setlist.id, id),
                    ),
                  );
                },
              ),
              SliverPadding(
                padding: const EdgeInsets.only(top: 4),
                sliver: SliverToBoxAdapter(
                  child: _DashedButton(
                    key: const Key('setlist_add_songs'),
                    label: l10n.setlistAddSongs,
                    height: 84,
                    fontSize: 25,
                    onTap: () => unawaited(addSongs(context, setlist)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A song: its number, name, tempo and instruments, and the handle that drags
/// it to another place.
class _SongRow extends StatelessWidget {
  const new({
    required this.index,
    required this.name,
    required this.tempo,
    required this.instruments,
    required this.tag,
    required this.picked,
    required this.onTap,
  });

  final int index;
  final String name;
  final double tempo;
  final List<String> instruments;

  /// `NOW` or `NEXT` while the set is played.
  final String? tag;
  final bool picked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bpm = tempo > 0 ? libraryBpm(tempo) : '—';
    return AnimatedContainer(
      key: Key('setlist_song_$index'),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      height: 84,
      decoration: BoxDecoration(
        color: picked
            ? context.libraryPalette.selectedFill
            : context.stagePalette.sheet,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: picked
              ? context.libraryPalette.selectedEdge
              : context.stagePalette.rowEdge,
          width: 2,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Semantics(
              button: true,
              selected: picked,
              label: name,
              value: [?tag, bpm, ...instruments].join(', '),
              excludeSemantics: true,
              child: LoopFocusable(
                radius: 12,
                onActivate: onTap,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onTap,
                  child: _SongGrid(
                    number: AppText(
                      '${index + 1}',
                      style: TextStyle(
                        color: context.libraryPalette.label,
                        fontSize: 25,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    name: Row(
                      spacing: 14,
                      children: [
                        Flexible(
                          child: AppText(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: context.stagePalette.ink,
                              fontSize: 25,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (tag case final tag?)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(end: 14),
                            child: LibraryTagChip(tag),
                          ),
                      ],
                    ),
                    tempo: AppText(
                      bpm,
                      maxLines: 1,
                      style: TextStyle(
                        color: context.libraryPalette.figure,
                        fontSize: 25,
                      ),
                    ),
                    instruments: AppText(
                      instruments.join(', '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.stagePalette.muted,
                        fontSize: 21,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          ReorderableDragStartListener(
            index: index,
            child: Semantics(
              label: context.l10n.setlistMove(name),
              child: SizedBox(
                key: Key('setlist_handle_$index'),
                width: _SongGrid.handle,
                child: ColoredBox(
                  color: Colors.transparent,
                  child: Icon(
                    LucideIcons.equal,
                    size: 30,
                    color: context.libraryPalette.label,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The song picked: its setup, what it starts with, and the buttons that open
/// it and take it out.
class _SongSide extends StatelessWidget {
  const new({
    required this.setlist,
    required this.song,
    required this.summary,
    required this.failure,
  });

  final Setlist setlist;
  final SetlistSong song;
  final SessionSummary summary;
  final Widget? failure;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(40, 40, 24, 32),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppText(
          summary.name,
          key: const Key('setlist_song_name'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: context.stagePalette.ink,
            fontSize: 56,
            fontWeight: FontWeight.w800,
            height: 1.1,
          ),
        ),
        const SizedBox(height: 28),
        _SongFacts(summary: summary),
        if (summary.instruments.isNotEmpty) ...[
          const SizedBox(height: 28),
          _SongInstruments(names: summary.instruments),
        ],
        // With nothing recorded there is only one way to start.
        if (summary.trackCount > 0) ...[
          const SizedBox(height: 28),
          _StartWith(setlist: setlist, song: song),
        ],
        const SizedBox(height: 14),
        LibraryPreviewRefusals(id: summary.id),
        const Spacer(),
        if (failure case final failure?) ...[
          failure,
          const SizedBox(height: 16),
        ],
        _SongActions(setlist: setlist, summary: summary),
      ],
    ),
  );
}

class _SongFacts extends StatelessWidget {
  const new({required this.summary});

  final SessionSummary summary;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final bpm = libraryBpm(summary.tempoBpm);
    final signature = '${summary.tsNum}/${summary.tsDen}';
    final mode = switch (summary.looperMode) {
      final mode? => looperModeLabels(l10n)[mode]!.label,
      null => null,
    };
    return Row(
      spacing: 32,
      children: [
        for (final (text, strong) in [
          if (summary.tempoBpm > 0) (l10n.libraryTempo(bpm), bpm),
          (signature, signature),
          if (mode != null) (l10n.libraryModeFact(mode), mode),
        ])
          Flexible(
            child: LibraryStrongText(
              text: text,
              strong: strong,
              style: TextStyle(color: context.stagePalette.muted, fontSize: 25),
            ),
          ),
      ],
    );
  }
}

class _SideHeading extends StatelessWidget {
  const new(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: AppText(
      text,
      style: TextStyle(
        color: context.libraryPalette.label,
        fontSize: 22,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _SongInstruments extends StatelessWidget {
  const new({required this.names});

  final List<String> names;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _SideHeading(context.l10n.setlistInstruments),
      Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          for (final name in names)
            Container(
              height: 64,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              decoration: BoxDecoration(
                color: context.stagePalette.column,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: context.libraryPalette.sheetRule,
                  width: 2,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 14,
                children: [
                  StageGlyphView(
                    glyph: StageGlyph.instruments,
                    color: context.stagePalette.muted,
                    size: 26,
                  ),
                  Flexible(
                    child: AppText(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.stagePalette.ink,
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    ],
  );
}

class _StartWith extends StatelessWidget {
  const new({required this.setlist, required this.song});

  final Setlist setlist;
  final SetlistSong song;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SideHeading(l10n.setlistStartWith),
        Row(
          spacing: 16,
          children: [
            for (final (savedLoops, label, note) in [
              (false, l10n.setlistEmptyTracks, l10n.setlistEmptyTracksNote),
              (true, l10n.setlistSavedLoops, l10n.setlistSavedLoopsNote),
            ])
              Expanded(
                child: _StartCard(
                  key: Key('setlist_start_${savedLoops ? 'loops' : 'empty'}'),
                  label: label,
                  note: note,
                  chosen: song.savedLoops == savedLoops,
                  onTap: () => unawaited(
                    context.read<SetlistsCubit>().startWith(
                      setlist.id,
                      song.session,
                      savedLoops: savedLoops,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _StartCard extends StatelessWidget {
  const new({
    required this.label,
    required this.note,
    required this.chosen,
    required this.onTap,
    super.key,
  });

  final String label;
  final String note;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ink = context.stagePalette.ink;
    // The edge grows inward, so the words stay where they are.
    final edge = chosen ? 3.0 : 2.0;
    return Semantics(
      button: true,
      selected: chosen,
      label: '$label. $note',
      excludeSemantics: true,
      child: LoopFocusable(
        radius: 14,
        onActivate: onTap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            height: 148,
            padding: EdgeInsets.symmetric(
              horizontal: 26 - edge,
              vertical: 22 - edge,
            ),
            decoration: BoxDecoration(
              color: chosen
                  ? context.stagePalette.holdRow
                  : context.stagePalette.sheet,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: chosen ? ink : context.stagePalette.edge,
                width: edge,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: [
                      AppText(
                        label,
                        maxLines: 1,
                        style: TextStyle(
                          color: ink,
                          fontSize: 27,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      AppText(
                        note,
                        maxLines: 2,
                        style: TextStyle(
                          color: context.stagePalette.muted,
                          fontSize: 20,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox.square(
                  dimension: 32,
                  child: chosen
                      ? DecoratedBox(
                          decoration: BoxDecoration(
                            color: ink,
                            shape: BoxShape.circle,
                          ),
                          child: Center(
                            child: LibraryGlyphView(
                              glyph: LibraryGlyph.tick,
                              color: context.stagePalette.band,
                              size: 19,
                              stroke: 3,
                            ),
                          ),
                        )
                      : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SongActions extends StatelessWidget {
  const new({required this.setlist, required this.summary});

  final Setlist setlist;
  final SessionSummary summary;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final playing = context.select<SetlistsCubit, SetlistPosition?>(
      (cubit) => cubit.state.saved.playing,
    );
    final running = playing?.setlist == setlist.id;
    final now = running && playing?.song == summary.id;
    final (:open, :busy) = context
        .select<SessionCubit, ({SessionId? open, bool busy})>(
          (cubit) => (
            open: cubit.state.currentSessionId,
            busy: cubit.state.status == SessionStatus.working,
          ),
        );
    final back = now && open == summary.id;
    return Row(
      children: [
        Expanded(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Row(
              spacing: 12,
              children: [
                LibraryButton(
                  key: const Key('setlist_open'),
                  look: LibraryButtonLook.primary,
                  label: back
                      ? l10n.libraryReturnToTracks
                      : running
                      ? l10n.setlistGoTo
                      : l10n.setlistStartHere,
                  fontSize: 23,
                  onTap: back
                      ? () => Navigator.popUntil(
                          context,
                          (route) => route.isFirst,
                        )
                      : busy
                      ? null
                      : () => unawaited(
                          openSetlistSong(context, setlist, summary),
                        ),
                ),
                LibraryButton(
                  key: const Key('setlist_open_in_sessions'),
                  label: l10n.setlistOpenInSessions,
                  fontSize: 23,
                  padding: 24,
                  onTap: () {
                    final library = context.read<LibraryCubit>()
                      ..filterFolder(const AllSessions())
                      ..search('')
                      ..showSection(LibrarySection.sessions);
                    unawaited(library.select(summary.id));
                  },
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 12),
        LibraryButton(
          key: const Key('setlist_remove'),
          label: l10n.setlistRemove,
          fontSize: 23,
          padding: 24,
          // The song now stays while its set is played.
          onTap: now
              ? null
              : () => unawaited(
                  context.read<SetlistsCubit>().removeSong(
                    setlist.id,
                    summary.id,
                  ),
                ),
        ),
      ],
    );
  }
}
