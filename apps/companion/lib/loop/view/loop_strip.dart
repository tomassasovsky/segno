import 'package:companion/common/name_text.dart';
import 'package:companion/common/tile_strip.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/loop/cubit/loop_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// All tracks and each track. A tap shows its settings.
class const LoopStrip({super.key}) extends StatelessWidget {
  static const double _leastTile = 54;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final isWide = context.isWide;
    return Semantics(
      container: true,
      label: context.l10n.loopStrip,
      explicitChildNodes: true,
      child: SizedBox(
        height: MediaQuery.textScalerOf(context)
            .clamp(maxScaleFactor: 1.5)
            .scale(scale(isWide ? 82 : 72)),
        child: BlocBuilder<LoopCubit, LoopState>(
          buildWhen: (previous, current) =>
              previous.channel != current.channel ||
              !listEquals([...previous.tracks.keys], [...current.tracks.keys]),
          builder: (context, state) {
            final channels = [null, ...state.tracks.keys];
            return TileStrip(
              count: channels.length,
              chosen: channels.indexOf(state.channel),
              before: (index) => switch (index) {
                0 => 0,
                1 => isWide ? 18 : 24,
                _ => 6,
              },
              leastTile: _leastTile,
              tileAt: (context, index) => _Tile(channel: channels[index]),
            );
          },
        ),
      ),
    );
  }
}

/// The tile of the track at [channel], or of all tracks.
class const _Tile({required final int? channel}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final colors = context.colors;
    final channel = this.channel;
    final (isChosen, trackName, own) = context
        .select<LoopCubit, (bool, String?, int)>(
          (cubit) => (
            cubit.state.channel == channel,
            cubit.state.tracks[channel]?.name,
            channel == null ? 0 : cubit.state.ownCount(channel),
          ),
        );
    final name = trackName ?? l10n.soundsAllTracksTile;
    final color = channel == null ? colors.label : colors.track(channel);
    final ownText = own == 0 ? l10n.loopDefaults : l10n.loopOwn(own);
    return CompanionTap(
      onTap: () => context.read<LoopCubit>().choose(channel),
      label: channel == null ? l10n.soundsAllTracks : '$name, $ownText',
      selected: isChosen,
      radius: context.spacing.tileCorner,
      ground: isChosen ? color : colors.tile,
      child: Padding(
        padding: EdgeInsets.all(scale(4)),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: scale(2),
          children: [
            SizedBox(
              height: scale(24),
              child: channel == null
                  ? CompanionIcon(
                      CompanionIcons.allTracks,
                      size: scale(24),
                      color: isChosen ? colors.onInk : color,
                    )
                  : FittedBox(
                      child: Text(
                        '${channel + 1}',
                        style: context.type.step.copyWith(
                          color: isChosen ? colors.onInk : color,
                          height: 1.15,
                        ),
                      ),
                    ),
            ),
            NameText(
              name,
              isOwn: channel == null,
              style: context.type.small.copyWith(
                fontWeight: FontWeight.w600,
                color: isChosen ? colors.onInk : colors.label,
              ),
            ),
            // A phone has no room for it, and its settings say it.
            if (channel != null && context.isWide)
              NameText(
                ownText,
                isOwn: true,
                style: context.type.caption.copyWith(
                  fontSize: scale(12),
                  color: isChosen ? colors.onInk : colors.dim,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
