import 'dart:async';

import 'package:companion/common/dialog_scroll.dart';
import 'package:companion/common/place_tile.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/board/spot_look.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Every other board, to put a copy of [pedal] at the end of one.
class const CopyPedalDialog({required final PedalInfo pedal, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<SoundsCubit>().state;
    final spots = [
      for (final spot in state.spots)
        if (spot != state.spot) spot,
    ];
    return CompanionDialog(
      title: l10n.soundsCopyPedal(pedal.name),
      closeLabel: l10n.close,
      scrolls: false,
      child: DialogScroll(
        slivers: [
          TileRows(
            count: spots.length,
            tileWidth: context.scale(208),
            rowGap: 8,
            builder: (context, index) {
              final spot = spots[index];
              final color = state.colorOf(spot, context.colors);
              final icon = state.iconOf(spot);
              return PlaceTile(
                mark: PlaceMark(
                  number: icon == null ? spot.index + 1 : null,
                  icon: icon,
                  color: color,
                ),
                name: state.nameOf(spot, l10n),
                isOwn: spot.stage == BoardStage.allTracks,
                color: color,
                onTap: () {
                  unawaited(context.read<SoundsCubit>().copyPedal(pedal, spot));
                  Navigator.pop(context);
                },
              );
            },
          ),
        ],
      ),
    );
  }
}
