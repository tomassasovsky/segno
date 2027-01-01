import 'dart:math' as math;

import 'package:companion/l10n/l10n.dart';
import 'package:companion/songs/cubit/songs_cubit.dart';
import 'package:companion/songs/view/song_text_field.dart';
import 'package:companion/songs/view/undo_message.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:songs_repository/songs_repository.dart';

/// The chosen part: its name, how long it is, where it stands and its words.
class const PartEditor({
  required final Song song,

  /// Of the part, from 0.
  required final int index,
  super.key,
}) extends StatelessWidget {
  /// Narrower than this, the name would have no room beside the buttons.
  static const double _oneRow = 650;

  /// What the buttons take of that row, in Spanish, where they are longest.
  static const double _buttons = 500;

  void _remove(BuildContext context, SongPart part) {
    final songs = context.read<SongsCubit>()..removePart();
    final l10n = context.l10n;
    showUndoMessage(
      CompanionToasts.of(context),
      message: l10n.songsPartRemoved(part.name),
      songs: songs,
      l10n: l10n,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final wide = context.isWide;
    final colors = context.colors;
    final songs = context.read<SongsCubit>();
    final part = song.parts[index];
    final isLast = index == song.parts.length - 1;
    // It is another field for another part, with an end of its own.
    final place = (song.id, index);

    final name = SongTextField(
      key: ValueKey((place, SongField.partName)),
      text: part.name,
      label: l10n.songsPartName,
      maxLength: SongBook.maxPartNameLength,
      style: Theme.of(context).textTheme.headlineSmall!.copyWith(
        fontSize: scale(wide ? 21 : 18),
        letterSpacing: -.5,
        height: 1.35,
      ),
      onChanged: (text) =>
          songs.type(SongField.partName, text, orElse: l10n.songsUnnamedPart),
      onDone: songs.commit,
    );
    final length = CompanionStepper(
      value: l10n.barCount(part.bars),
      lessLabel: l10n.songsShorter,
      moreLabel: l10n.songsLonger,
      onLess: part.bars > 1 ? songs.shorter : null,
      onMore: part.bars < SongBook.maxBars ? songs.longer : null,
    );
    final moves = [
      CompanionButton.icon(
        icon: CompanionIcons.back,
        label: l10n.songsPartEarlier,
        onPressed: index > 0 ? songs.movePartEarlier : null,
      ),
      CompanionButton.icon(
        icon: CompanionIcons.next,
        label: l10n.songsPartLater,
        onPressed: isLast ? null : songs.movePartLater,
      ),
    ];
    final others = [
      CompanionButton(label: l10n.songsPartCopy, onPressed: songs.copyPart),
      CompanionButton.icon(
        icon: CompanionIcons.remove,
        label: l10n.songsPartRemove,
        onPressed: song.parts.length > 1 ? () => _remove(context, part) : null,
      ),
    ];

    return Container(
      margin: wide
          ? EdgeInsets.fromLTRB(scale(20), scale(6), scale(20), scale(18))
          : EdgeInsets.fromLTRB(scale(12), scale(4), scale(12), scale(12)),
      padding: wide
          ? EdgeInsets.symmetric(horizontal: scale(16), vertical: scale(14))
          : EdgeInsets.symmetric(horizontal: scale(14), vertical: scale(10)),
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(scale(18)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final gap = scale(8);
              final room =
                  constraints.maxWidth /
                  MediaQuery.textScalerOf(context).scale(1);
              if (room >= scale(_oneRow)) {
                return Row(
                  spacing: gap,
                  children: [
                    SizedBox(
                      width: math.min(scale(190), room - scale(_buttons)),
                      child: name,
                    ),
                    length,
                    const Spacer(),
                    ...moves,
                    ...others,
                  ],
                );
              }
              return Column(
                children: [
                  Row(
                    spacing: gap,
                    children: [
                      Expanded(child: name),
                      ...others,
                    ],
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: length,
                        ),
                      ),
                      ...moves,
                    ],
                  ),
                ],
              );
            },
          ),
          SizedBox(height: scale(6)),
          SizedBox(
            height: scale(
              !wide
                  ? 104
                  : MediaQuery.heightOf(context) <= 790
                  ? 84
                  : 132,
            ),
            child: SongTextField(
              key: ValueKey((place, SongField.words)),
              text: part.words,
              label: l10n.songsWordsFor(part.name),
              hint: l10n.songsWordsHint,
              style: context.type.field.copyWith(
                color: colors.ink,
                fontSize: scale(wide ? 19 : 17),
                fontWeight: FontWeight.w600,
                height: wide ? 1.55 : 1.45,
              ),
              onChanged: (text) => songs.type(SongField.words, text),
              onDone: songs.commit,
            ),
          ),
        ],
      ),
    );
  }
}
