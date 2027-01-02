import 'dart:math' as math;

import 'package:companion/common/input_picture.dart';
import 'package:companion/common/name_text.dart';
import 'package:companion/common/small_pedals.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/board/spot_look.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/view/level_line.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Everything with a board, and what is on it. A tap opens it.
class const SoundsStrip({super.key}) extends StatelessWidget {
  static const double _lowBelow = 790;

  /// The least width of a tile where all are in sight. With less they scroll.
  static const double _leastTile = 54;

  static bool _isLow(BuildContext context) =>
      context.isWide && MediaQuery.heightOf(context) <= _lowBelow;

  /// The height it takes.
  static double heightOf(BuildContext context) {
    final name = context.type.small.fontSize! * 1.35;
    return context.scale(
          _isLow(context)
              ? 92
              : context.isWide
              ? 112
              : 96,
        ) +
        MediaQuery.textScalerOf(context).scale(name) -
        name;
  }

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: context.l10n.soundsRigs,
    explicitChildNodes: true,
    child: SizedBox(
      height: heightOf(context),
      child: BlocBuilder<SoundsCubit, SoundsState>(
        buildWhen: (previous, current) =>
            !listEquals(previous.spots, current.spots),
        builder: (context, state) {
          final spots = state.spots;
          double before(int index) => switch (index) {
            0 => 0,
            // Inputs, tracks and what plays them stand a little apart.
            _ when _groupOf(spots[index]) != _groupOf(spots[index - 1]) => 18,
            _ => 6,
          };
          final gaps = [
            for (var index = 0; index < spots.length; index++) before(index),
          ].fold<double>(0, (sum, gap) => sum + gap);
          return LayoutBuilder(
            builder: (context, constraints) =>
                context.isWide &&
                    constraints.maxWidth - gaps >= _leastTile * spots.length
                ? Row(
                    children: [
                      for (final (index, spot) in spots.indexed) ...[
                        SizedBox(width: before(index)),
                        Expanded(child: _Tile(spot: spot)),
                      ],
                    ],
                  )
                : _ScrollingTiles(spots: spots, before: before),
          );
        },
      ),
    ),
  );

  static int _groupOf(BoardPlace spot) => switch (spot.stage) {
    BoardStage.input => 0,
    BoardStage.track || BoardStage.loop => 1,
    BoardStage.allTracks || BoardStage.output => 2,
  };
}

/// The tiles where there is no room for all, as on a phone. The chosen one is
/// in sight, also when another page chose it.
class const _ScrollingTiles({
  required final List<BoardPlace> spots,

  /// The room before a tile, by its index.
  required final double Function(int index) before,
}) extends StatefulWidget {
  @override
  State<_ScrollingTiles> createState() => _ScrollingTilesState();
}

class _ScrollingTilesState extends State<_ScrollingTiles> {
  static const double _tile = 74;
  static const double _edge = 12;

  late final ScrollController _scroll = ScrollController(
    onAttach: (_) => WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _show(context.read<SoundsCubit>().state.spot);
    }),
  );

  void _show(BoardPlace? spot) {
    final index = spot == null ? -1 : widget.spots.indexOf(spot);
    if (index < 0 || !_scroll.hasClients) return;
    var left = 0.0;
    for (var i = 0; i <= index; i++) {
      left += widget.before(i) + (i < index ? _tile : 0);
    }
    final position = _scroll.position;
    // With the edge before it and after it.
    final least = left + _tile + _edge * 2 - position.viewportDimension;
    final to = clampDouble(position.pixels, math.min(least, left), left);
    if (to != position.pixels) position.jumpTo(to);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BlocListener<SoundsCubit, SoundsState>(
    listenWhen: (previous, current) => previous.spot != current.spot,
    listener: (context, state) => _show(state.spot),
    child: ListView.builder(
      controller: _scroll,
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: _edge),
      itemCount: widget.spots.length,
      itemBuilder: (context, index) => Padding(
        padding: EdgeInsets.only(left: widget.before(index)),
        child: SizedBox(
          width: _tile,
          child: _Tile(spot: widget.spots[index]),
        ),
      ),
    ),
  );
}

/// What a tile shows. A level that turns is not in it, so it changes nothing.
typedef _TileFacts = ({
  String name,
  CompanionIcons? icon,
  bool isMuted,
  bool isEmpty,
  bool isSilenced,
  bool isChosen,
  Color color,
  List<LookInfo> looks,
});

class const _Tile({required final BoardPlace spot}) extends StatelessWidget {
  _TileFacts? _factsIn(
    SoundsState state,
    CompanionColors colors,
    AppLocalizations l10n,
  ) {
    final BoardPlace(:stage, :index) = spot;
    final isChosen = state.spot == spot;
    final color = state.colorOf(spot, colors);
    final sharedLooks = state.shared?.looks[spot.text] ?? const [];
    return switch (stage) {
      BoardStage.input => switch (state.inputs[index]) {
        final input? => (
          name: input.name,
          icon: input.source.icon,
          isMuted: input.muted,
          isEmpty: false,
          isSilenced: false,
          isChosen: isChosen,
          color: color,
          looks: input.looks,
        ),
        null => null,
      },
      BoardStage.track || BoardStage.loop => switch (state.tracks[index]) {
        final track? => (
          name: track.name,
          icon: null,
          isMuted: track.muted,
          isEmpty: track.state == TrackState.empty,
          isSilenced: state.isSilenced(index),
          isChosen: isChosen,
          color: color,
          looks: track.looks,
        ),
        null => null,
      },
      BoardStage.allTracks => (
        name: l10n.soundsAllTracksTile,
        icon: CompanionIcons.allTracks,
        isMuted: false,
        isEmpty: false,
        isSilenced: false,
        isChosen: isChosen,
        color: color,
        looks: sharedLooks,
      ),
      BoardStage.output => switch (state.outputs[index]) {
        final output? => (
          name: output.name,
          icon: CompanionIcons.speaker,
          isMuted: output.mix.muted,
          isEmpty: false,
          isSilenced: false,
          isChosen: isChosen,
          color: color,
          looks: sharedLooks,
        ),
        null => null,
      },
    };
  }

  @override
  Widget build(BuildContext context) =>
      BlocSelector<SoundsCubit, SoundsState, Object?>(
        selector: (state) => _factsIn(state, context.colors, context.l10n),
        builder: (context, _) {
          final facts = _factsIn(
            context.read<SoundsCubit>().state,
            context.colors,
            context.l10n,
          );
          return facts == null
              ? const SizedBox.shrink()
              : _TileBody(spot: spot, facts: facts);
        },
      );
}

class const _TileBody({
  required final BoardPlace spot,
  required final _TileFacts facts,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final isLow = SoundsStrip._isLow(context);
    final radius = context.spacing.tileCorner;
    final isDim = facts.isMuted || facts.isEmpty || facts.isSilenced;
    final mark = facts.isChosen ? colors.onInk : facts.color;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: CompanionTap(
        onTap: () => context.read<SoundsCubit>().choose(spot),
        label: [
          if (spot.stage == BoardStage.allTracks)
            context.l10n.soundsAllTracks
          else
            facts.name,
          if (facts.isMuted)
            context.l10n.trackMuted
          else if (facts.isSilenced)
            context.l10n.soundsSilencedBySolo,
        ].join(', '),
        selected: facts.isChosen,
        radius: radius,
        ground: facts.isChosen ? facts.color : colors.tile,
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  scale(6),
                  scale(isLow ? 7 : 9),
                  scale(6),
                  scale(4),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Opacity(
                      opacity: isDim && !facts.isChosen ? .45 : 1,
                      child: SizedBox(
                        height: scale(24),
                        child: facts.icon == null
                            ? FittedBox(
                                child: Text(
                                  '${spot.index + 1}',
                                  style: context.type.step.copyWith(
                                    color: mark,
                                    height: 1.15,
                                  ),
                                ),
                              )
                            : CompanionIcon(
                                facts.icon!,
                                size: scale(24),
                                color: mark,
                              ),
                      ),
                    ),
                    SmallPedals(
                      looks: facts.looks,
                      most: 3,
                      height: scale(isLow ? 18 : 24),
                    ),
                    NameText(
                      facts.name,
                      isOwn: spot.stage == BoardStage.allTracks,
                      style: context.type.small.copyWith(
                        fontWeight: FontWeight.w600,
                        color: facts.isChosen
                            ? colors.onInk
                            : isDim
                            ? colors.dim
                            : colors.label,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            LevelLine(spot: spot, color: mark),
          ],
        ),
      ),
    );
  }
}
