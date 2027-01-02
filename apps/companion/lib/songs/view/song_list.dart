import 'dart:async';

import 'package:companion/connect/connect.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/songs/cubit/songs_cubit.dart';
import 'package:companion/songs/song_length.dart';
import 'package:companion/songs/view/new_song.dart';
import 'package:companion/songs/view/song_row.dart';
import 'package:companion/songs/view/undo_message.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:songs_repository/songs_repository.dart';

/// The set in its order, and the songs that are not in it.
class const SongList({
  /// What a tap on a song does, once it is the open one.
  required final VoidCallback onOpened,
  super.key,
}) extends StatelessWidget {
  void _add(BuildContext context, Song song) {
    final songs = context.read<SongsCubit>()..addToSet(song.id);
    final l10n = context.l10n;
    showUndoMessage(
      CompanionToasts.of(context),
      message: l10n.songsAdded(song.name),
      songs: songs,
      l10n: l10n,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final wide = context.isWide;
    final state = context.watch<SongsCubit>().state;
    final songs = context.read<SongsCubit>();
    final set = state.book.inSet;
    final others = state.book.notInSet;

    void open(Song song) {
      songs.open(song.id);
      onOpened();
    }

    // On a phone the list covers the open song, so none is marked.
    bool isOpen(Song song) => wide && song.id == state.song?.id;

    final sides = wide
        ? EdgeInsets.only(left: scale(22), right: scale(12))
        : EdgeInsets.symmetric(horizontal: context.spacing.pagePhone);
    // The rows' own ground reaches further out than the words around them.
    final words = sides + EdgeInsets.symmetric(horizontal: scale(6));
    return CustomScrollView(
      // It is gone while a phone shows a song, and comes back where it was.
      key: const PageStorageKey('songs'),
      slivers: [
        SliverPadding(
          padding: words.copyWith(top: scale(wide ? 20 : 12)),
          sliver: SliverToBoxAdapter(child: _SetHead(book: state.book)),
        ),
        if (!wide)
          SliverPadding(
            // The words of the status start where the others do.
            padding: EdgeInsets.only(left: scale(3), top: scale(6)),
            sliver: const SliverToBoxAdapter(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: WayToConsole(),
              ),
            ),
          ),
        SliverPadding(
          padding: sides.copyWith(top: scale(wide ? 16 : 6)),
          sliver: _SetRows(state: state, isOpen: isOpen, onOpen: open),
        ),
        SliverPadding(
          padding: words,
          sliver: SliverList.list(
            children: [
              if (set.isEmpty) _Hint(context.l10n.songsSetEmpty),
              SizedBox(height: scale(17)),
              const _OthersHead(),
              if (others.isEmpty) _Hint(context.l10n.songsAllInSet),
            ],
          ),
        ),
        SliverPadding(
          padding: sides.copyWith(top: scale(16)),
          sliver: SliverList.builder(
            itemCount: others.length,
            itemBuilder: (context, index) => Padding(
              padding: EdgeInsets.only(bottom: scale(6)),
              child: SongRow(
                song: others[index],
                session: state.sessionOf(others[index]),
                trackCount: state.trackCount,
                isOpen: isOpen(others[index]),
                onOpen: () => open(others[index]),
                trailing: AddSongButton(
                  song: others[index].name,
                  onAdd: () => _add(context, others[index]),
                ),
              ),
            ),
          ),
        ),
        SliverPadding(
          padding: words.copyWith(top: scale(14), bottom: scale(20)),
          sliver: SliverToBoxAdapter(child: _Hint(context.l10n.songsWhere)),
        ),
      ],
    );
  }
}

/// The songs of the set, which can change places.
class const _SetRows({
  required final SongsState state,
  required final bool Function(Song song) isOpen,
  required final ValueChanged<Song> onOpen,
}) extends StatefulWidget {
  @override
  State<_SetRows> createState() => _SetRowsState();
}

class _SetRowsState extends State<_SetRows> {
  /// Of the grips, by song. The list makes a row anew at its new place, and
  /// the focus is to go along: the next press of a key moves the song on.
  final Map<String, FocusNode> _focus = {};

  @override
  void dispose() {
    for (final node in _focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final songs = context.read<SongsCubit>();
    final state = widget.state;
    final set = state.book.inSet;
    return SliverReorderableList(
      itemCount: set.length,
      onReorderItem: (from, to) => songs.moveInSet(set[from].id, to),
      proxyDecorator: (child, _, _) => _LiftedRow(child: child),
      itemBuilder: (context, index) {
        final song = set[index];
        return Padding(
          key: ValueKey(song.id),
          padding: EdgeInsets.only(bottom: context.scale(6)),
          child: SongRow(
            song: song,
            session: state.sessionOf(song),
            trackCount: state.trackCount,
            isOpen: widget.isOpen(song),
            onOpen: () => widget.onOpen(song),
            trailing: SongGrip(
              song: song.name,
              index: index,
              count: set.length,
              onMove: (to) => songs.moveInSet(song.id, to),
              focusNode: _focus.putIfAbsent(song.id, FocusNode.new),
            ),
          ),
        );
      },
    );
  }
}

/// The name of the set, and how much is in it.
class const _SetHead({required final SongBook book}) extends StatelessWidget {
  Future<void> _rename(BuildContext context) async {
    final songs = context.read<SongsCubit>();
    final l10n = context.l10n;
    final name = await showNameDialog(
      context: context,
      title: l10n.songsNameSet,
      name: _nameOf(l10n),
      fieldLabel: l10n.nameLabel,
      saveLabel: l10n.save,
      cancelLabel: l10n.cancel,
      emptyError: l10n.nameEmpty,
    );
    if (name != null) songs.renameSet(name);
  }

  String _nameOf(AppLocalizations l10n) =>
      book.setName.isEmpty ? l10n.songsYourSet : book.setName;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<SongsCubit>().state;
    final set = book.inSet;
    final length = set.fold(
      Duration.zero,
      (length, song) =>
          length +
          (lengthOf(song, session: state.sessionOf(song)) ?? Duration.zero),
    );
    return Row(
      spacing: context.scale(10),
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: context.scale(3),
            children: [
              Semantics(
                header: true,
                child: Text(
                  _nameOf(l10n),
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
              Text(
                l10n.songsSummary(set.length, (length.inSeconds / 60).round()),
                style: context.type.small.copyWith(color: context.colors.dim),
              ),
            ],
          ),
        ),
        CompanionButton(
          label: l10n.songsRename,
          onPressed: () => unawaited(_rename(context)),
        ),
      ],
    );
  }
}

class const _OthersHead() extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Row(
    spacing: context.scale(10),
    children: [
      Expanded(
        child: Semantics(
          header: true,
          child: Text(
            context.l10n.songsNotInSet,
            style: context.type.label.copyWith(
              color: context.colors.sub,
              fontWeight: FontWeight.w700,
              letterSpacing: -.3,
              height: 1.15,
            ),
          ),
        ),
      ),
      CompanionButton(
        label: context.l10n.songsNew,
        icon: CompanionIcons.add,
        onPressed: () => unawaited(makeNewSong(context)),
      ),
    ],
  );
}

class const _Hint(final String text) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(vertical: context.scale(10)),
    child: Text(
      text,
      style: context.type.small.copyWith(color: context.colors.dim),
    ),
  );
}

/// The row under the finger.
class const _LiftedRow({required final Widget child}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: Stack(
      children: [
        Positioned.fill(
          // The room between two rows is not lifted.
          bottom: context.scale(6),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: context.colors.lifted,
              borderRadius: BorderRadius.circular(context.spacing.tileCorner),
              boxShadow: const [
                BoxShadow(offset: Offset(0, 14), blurRadius: 34),
              ],
            ),
          ),
        ),
        child,
      ],
    ),
  );
}
