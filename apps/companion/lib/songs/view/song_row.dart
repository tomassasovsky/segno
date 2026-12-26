import 'package:companion/l10n/l10n.dart';
import 'package:companion/songs/song_length.dart';
import 'package:companion/songs/view/song_map.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:songs_repository/songs_repository.dart';

/// A song in the list. A tap opens it, and [trailing] is what else it can do.
class const SongRow({
  required final Song song,

  /// Its session, when the console has it.
  required final SessionItem? session,
  required final int trackCount,
  required final bool isOpen,
  required final VoidCallback onOpen,
  required final Widget trailing,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final l10n = context.l10n;
    final corner = context.spacing.tileCorner;
    final length = lengthOf(song, session: session);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: isOpen ? colors.ink : null,
        borderRadius: BorderRadius.circular(corner),
      ),
      child: Row(
        children: [
          Expanded(
            child: CompanionTap(
              onTap: onOpen,
              selected: isOpen,
              radius: corner,
              minSize: Size(0, scale(76)),
              child: Padding(
                padding: EdgeInsets.fromLTRB(scale(9), scale(8), 0, scale(8)),
                child: Row(
                  spacing: scale(13),
                  children: [
                    SongMap(song: song, trackCount: trackCount),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            song.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.type.name.copyWith(
                              color: isOpen ? colors.onInk : colors.ink,
                            ),
                          ),
                          Text(
                            length == null
                                ? l10n.barCount(barsOf(song))
                                : l10n.songsRowDetail(
                                    song.bpm!.round(),
                                    lengthText(length),
                                  ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.type.small.copyWith(
                              color: isOpen ? _onInkDim : colors.dim,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          SizedBox(
            width: scale(46),
            height: scale(76),
            child: DefaultTextStyle.merge(
              style: TextStyle(color: isOpen ? _onInkDim : colors.dim),
              child: trailing,
            ),
          ),
        ],
      ),
    );
  }
}

/// Second rank on the white ground of the open song.
const Color _onInkDim = Color(0xFF6B6B75);

/// Moves a song in the set: dragged, with the arrow keys, or step by step with
/// a screen reader.
class const SongGrip({
  required final String song,

  /// Its place in the set, from 0.
  required final int index,
  required final int count,
  required final ValueChanged<int> onMove,
  required final FocusNode focusNode,
  super.key,
}) extends StatelessWidget {
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => -1,
      LogicalKeyboardKey.arrowDown => 1,
      _ => 0,
    };
    if (step == 0) return KeyEventResult.ignored;
    final to = index + step;
    if (event is! KeyUpEvent && to >= 0 && to < count) onMove(to);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isFirst = index == 0;
    final isLast = index == count - 1;
    return Semantics(
      container: true,
      label: l10n.songsMove(song),
      value: l10n.playingPlace(index + 1, count),
      // More is further up in the list.
      increasedValue: isFirst ? null : l10n.playingPlace(index, count),
      decreasedValue: isLast ? null : l10n.playingPlace(index + 2, count),
      onIncrease: isFirst ? null : () => onMove(index - 1),
      onDecrease: isLast ? null : () => onMove(index + 1),
      child: ReorderableDragStartListener(
        index: index,
        child: FocusRing(
          radius: context.spacing.tileCorner,
          child: Focus(
            focusNode: focusNode,
            onKeyEvent: _onKey,
            child: ColoredBox(
              color: Colors.transparent,
              child: Center(
                child: CompanionIcon(
                  CompanionIcons.grip,
                  size: context.scale(20),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Puts a song in the set.
class const AddSongButton({
  required final String song,
  required final VoidCallback onAdd,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => CompanionTap(
    onTap: onAdd,
    label: context.l10n.songsAdd(song),
    radius: context.spacing.tileCorner,
    child: Center(
      child: CompanionIcon(
        CompanionIcons.add,
        size: context.scale(20),
        color: context.colors.sub,
        stroke: 2.4,
      ),
    ),
  );
}
