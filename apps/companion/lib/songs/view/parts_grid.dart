import 'dart:math' as math;

import 'package:companion/l10n/l10n.dart';
import 'package:companion/songs/cubit/songs_cubit.dart';
import 'package:companion/songs/song_length.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:songs_repository/songs_repository.dart';

/// Which track plays in which part: a column for each part, as wide as it is
/// long, and in it a square for each track.
class const PartsGrid({super.key}) extends StatefulWidget {
  @override
  State<PartsGrid> createState() => _PartsGridState();
}

class _PartsGridState extends State<PartsGrid> {
  static const double _gap = 5;
  static const double _leastRow = 44;
  static const double _leastColumn = 62;

  final ScrollController _along = ScrollController();

  /// On the chosen part.
  final GlobalKey _chosen = GlobalKey();

  @override
  void dispose() {
    _along.dispose();
    super.dispose();
  }

  /// Brings the chosen part to where it can be seen: a new one is past the
  /// edge.
  void _showChosen() => WidgetsBinding.instance.addPostFrameCallback((_) {
    final column = _chosen.currentContext;
    if (!mounted || column == null) return;
    final still = context.isStill;
    for (final policy in [
      ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    ]) {
      _along.position.ensureVisible(
        column.findRenderObject()!,
        alignmentPolicy: policy,
        duration: still ? Duration.zero : const Duration(milliseconds: 200),
      );
    }
  });

  @override
  Widget build(BuildContext context) => BlocConsumer<SongsCubit, SongsState>(
    listenWhen: (before, now) =>
        before.song?.id != now.song?.id ||
        before.part != now.part ||
        before.song?.parts.length != now.song?.parts.length,
    listener: (_, _) => _showChosen(),
    buildWhen: (_, now) => now.song != null,
    builder: (context, state) => LayoutBuilder(
      builder: (context, constraints) {
        final scale = context.scale;
        final wide = context.isWide;
        final song = state.song!;
        final names = scale(wide ? 118 : 80);
        final head = scale(46);
        final add = scale(56);
        final room = constraints.maxWidth - names - add - scale(24);
        final perBar = wide
            ? math.max(scale(15), room / barsOf(song))
            : scale(17);
        final row = math.max(
          MediaQuery.textScalerOf(context).scale(_leastRow),
          (constraints.maxHeight - scale(8) - head) / state.trackCount - _gap,
        );
        return SingleChildScrollView(
          padding: EdgeInsets.only(bottom: scale(8)),
          child: SizedBox(
            height: head + state.trackCount * (row + _gap),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _TrackNames(width: names, head: head, row: row, state: state),
                Expanded(
                  child: SingleChildScrollView(
                    controller: _along,
                    scrollDirection: Axis.horizontal,
                    padding: EdgeInsets.only(right: scale(20)),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (index, part) in song.parts.indexed)
                          Padding(
                            key: index == state.part ? _chosen : null,
                            padding: const EdgeInsets.only(right: _gap),
                            child: SizedBox(
                              width:
                                  math.max(
                                    scale(_leastColumn),
                                    part.bars * perBar,
                                  ) -
                                  _gap,
                              child: _PartColumn(
                                index: index,
                                part: part,
                                isChosen: index == state.part,
                                head: head,
                                state: state,
                              ),
                            ),
                          ),
                        SizedBox(width: add, child: const _AddPart()),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

String _nameOf(AppLocalizations l10n, SongsState state, int track) =>
    state.trackName(track) ?? l10n.songsTrack(track + 1);

/// The names of the tracks, which stay while the parts move beside them.
class const _TrackNames({
  required final double width,
  required final double head,
  required final double row,
  required final SongsState state,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.colors.well,
    child: Padding(
      padding: EdgeInsets.only(
        left: context.scale(context.isWide ? 20 : 12),
        top: head,
      ),
      child: SizedBox(
        width: width - context.scale(context.isWide ? 20 : 12),
        // Each square says it again.
        child: ExcludeSemantics(
          child: Column(
            children: [
              for (var track = 0; track < state.trackCount; track++)
                Padding(
                  padding: const EdgeInsets.only(
                    top: _PartsGridState._gap,
                    right: 6,
                  ),
                  child: SizedBox(
                    height: row,
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        _nameOf(context.l10n, state, track),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.type.button.copyWith(
                          color: context.colors.track(track),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

class const _PartColumn({
  required final int index,
  required final SongPart part,
  required final bool isChosen,
  required final double head,
  required final SongsState state,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final songs = context.read<SongsCubit>();
    final l10n = context.l10n;
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: head,
          child: _PartHead(
            part: part,
            isChosen: isChosen,
            onTap: () => songs.openPart(index),
          ),
        ),
        for (var track = 0; track < state.trackCount; track++)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: _PartsGridState._gap),
              child: CompanionTap(
                onTap: () => songs.switchTrack(index, track),
                label: l10n.songsCell(
                  _nameOf(l10n, state, track),
                  part.name,
                  index + 1,
                ),
                toggled: part.tracks.contains(track),
                radius: context.spacing.squareCorner,
                // The drawing has the loop's wave in a paler square. The
                // console sends no wave here, so the colour says it alone.
                ground: part.tracks.contains(track)
                    ? colors.linkedSquare(colors.track(track))
                    : colors.emptySquare,
                child: const SizedBox.expand(),
              ),
            ),
          ),
      ],
    );
  }
}

/// The name of a part and its bars. A tap chooses it.
class const _PartHead({
  required final SongPart part,
  required final bool isChosen,
  required final VoidCallback onTap,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    return CompanionTap(
      onTap: onTap,
      selected: isChosen,
      label: '${part.name}, ${context.l10n.barCount(part.bars)}',
      radius: scale(9),
      ground: isChosen ? colors.ink : Colors.transparent,
      child: Padding(
        // Little enough that a short part still shows the start of its name.
        padding: EdgeInsets.symmetric(horizontal: scale(7)),
        child: Row(
          spacing: scale(4),
          children: [
            Expanded(
              child: Text(
                part.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.type.button.copyWith(
                  color: isChosen ? colors.onInk : colors.label,
                  fontSize: scale(15),
                ),
              ),
            ),
            Text(
              '${part.bars}',
              style: context.type.caption.copyWith(
                color: isChosen ? colors.off : colors.dim,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class const _AddPart() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final songs = context.read<SongsCubit>();
    final corner = context.scale(9);
    return CompanionTap(
      onTap: () => songs.addPart(
        l10n.songsPartNumber(songs.state.song!.parts.length + 1),
      ),
      label: l10n.songsAddPart,
      radius: corner,
      child: DashedBox(
        radius: corner,
        child: Center(
          child: CompanionIcon(
            CompanionIcons.add,
            color: context.colors.sub,
            stroke: 2.4,
          ),
        ),
      ),
    );
  }
}
