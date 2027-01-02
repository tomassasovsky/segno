import 'dart:async';
import 'dart:math' as math;

import 'package:companion/l10n/l10n.dart';
import 'package:companion/songs/cubit/songs_cubit.dart';
import 'package:companion/songs/song_length.dart';
import 'package:companion/songs/view/part_editor.dart';
import 'package:companion/songs/view/parts_grid.dart';
import 'package:companion/songs/view/remove_song_dialog.dart';
import 'package:companion/songs/view/session_button.dart';
import 'package:companion/songs/view/song_text_field.dart';
import 'package:companion/songs/view/songs_page.dart';
import 'package:companion/songs/view/undo_message.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:songs_repository/songs_repository.dart';

/// The open song: its name, its parts, and the words of the chosen one.
class const SongEditor({super.key}) extends StatelessWidget {
  /// With less than this it scrolls: a keyboard leaves half a screen.
  static const double _leastHeight = 520;

  @override
  Widget build(BuildContext context) => BlocBuilder<SongsCubit, SongsState>(
    // The page goes with the last song, a moment after it.
    buildWhen: (_, now) => now.song != null,
    builder: (context, state) => LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: SizedBox(
          height: math.max(
            constraints.maxHeight,
            MediaQuery.textScalerOf(context).scale(context.scale(_leastHeight)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SongHeader(song: state.song!, state: state),
              const Expanded(child: PartsGrid()),
              PartEditor(song: state.song!, index: state.part),
            ],
          ),
        ),
      ),
    ),
  );
}

class const _SongHeader({
  required final Song song,
  required final SongsState state,
}) extends StatelessWidget {
  /// Narrower than this, it takes two rows: one would cut off the name.
  static const double _oneRow = 700;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final wide = context.isWide;
    final length = lengthOf(song, session: state.sessionOf(song));
    return Padding(
      padding: wide
          ? EdgeInsets.fromLTRB(scale(20), scale(28), scale(20), scale(12))
          : EdgeInsets.symmetric(
              horizontal: context.spacing.pagePhone,
              vertical: scale(10),
            ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final gap = scale(10);
          // Large text needs the second row sooner.
          final room =
              constraints.maxWidth / MediaQuery.textScalerOf(context).scale(1);
          final name = [
            if (!wide)
              CompanionButton.icon(
                icon: CompanionIcons.back,
                label: context.l10n.songsBack,
                onPressed: () => SongsView.showList(context),
              ),
            Expanded(child: _SongName(song: song)),
          ];
          if (room >= scale(_oneRow)) {
            return Row(
              spacing: gap,
              children: [
                ...name,
                _SongTempo(bpm: song.bpm),
                // The drawing leaves it out where there is less room.
                if (length != null && room >= scale(760))
                  _SongLength(length: length),
                _UndoButton(canUndo: state.canUndo),
                _RemoveButton(song: song),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: scale(190)),
                  child: SessionButton(song: song, state: state),
                ),
              ],
            );
          }
          return Column(
            spacing: gap,
            children: [
              Row(
                spacing: scale(4),
                children: [
                  ...name,
                  _UndoButton(canUndo: state.canUndo),
                  _RemoveButton(song: song),
                ],
              ),
              Row(
                spacing: gap,
                children: [
                  _SongTempo(bpm: song.bpm),
                  Expanded(
                    child: SessionButton(song: song, state: state),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class const _SongName({required final Song song}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final songs = context.read<SongsCubit>();
    return SongTextField(
      key: ValueKey(song.id),
      text: song.name,
      label: l10n.songsName,
      maxLength: SongBook.maxNameLength,
      style: Theme.of(context).textTheme.headlineSmall!.copyWith(
        fontSize: context.scale(
          MediaQuery.widthOf(context) > 1100
              ? 27
              : context.isWide
              ? 23
              : 24,
        ),
        letterSpacing: -.5,
        height: 1.35,
      ),
      onChanged: (text) =>
          songs.type(SongField.name, text, orElse: l10n.songsUnnamed),
      onDone: songs.commit,
    );
  }
}

class const _SongTempo({required final double? bpm}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final songs = context.read<SongsCubit>();
    final bpm = this.bpm;
    return CompanionStepper(
      value: bpm == null ? l10n.playingNoTempo : l10n.tempo(bpm.round()),
      lessLabel: l10n.playingSlower,
      moreLabel: l10n.playingFaster,
      onLess: bpm == null || bpm > SongsCubit.minBpm ? songs.slower : null,
      onMore: bpm == null || bpm < SongsCubit.maxBpm ? songs.faster : null,
    );
  }
}

class const _SongLength({required final Duration length})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Text(
    lengthText(length),
    style: context.type.value.copyWith(
      color: context.colors.sub,
      fontSize: context.scale(15),
    ),
  );
}

class const _UndoButton({required final bool canUndo}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final songs = context.read<SongsCubit>();
    // A finger here does not end a go at a field first: only while the player
    // types is it known that the undo means what is typed.
    return TextFieldTapRegion(
      child: CompanionButton.icon(
        icon: CompanionIcons.undo,
        label: context.l10n.undo,
        onPressed: canUndo
            ? () {
                songs.undo();
                // Only a field: the button keeps the keyboard's focus, for the
                // next step.
                final focus = FocusManager.instance.primaryFocus;
                if (focus?.context
                        ?.findAncestorStateOfType<EditableTextState>() !=
                    null) {
                  focus?.unfocus();
                }
              }
            : null,
      ),
    );
  }
}

class const _RemoveButton({required final Song song}) extends StatelessWidget {
  Future<void> _remove(BuildContext context) async {
    final songs = context.read<SongsCubit>();
    final toasts = CompanionToasts.of(context);
    final l10n = context.l10n;
    final removal = await askSongRemoval(
      context,
      name: song.name,
      isInSet: songs.state.book.order.contains(song.id),
    );
    switch (removal) {
      case null:
        return;
      case SongRemoval.fromSet:
        songs.takeOutOfSet(song.id);
      case SongRemoval.forGood:
        songs.delete(song.id);
        // The song that a phone would show in its place is any other one.
        if (context.mounted) SongsView.showList(context);
    }
    showUndoMessage(
      toasts,
      message: removal == SongRemoval.fromSet
          ? l10n.songsTakenOut(song.name)
          : l10n.songsDeleted(song.name),
      songs: songs,
      l10n: l10n,
    );
  }

  @override
  Widget build(BuildContext context) => CompanionButton.icon(
    icon: CompanionIcons.remove,
    label: context.l10n.songsRemove(song.name),
    onPressed: () => unawaited(_remove(context)),
  );
}
