import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/cubit/spot_settings_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Which way the track plays.
class const SpotDirection({required final TrackDirection direction, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return CompanionSegmented<bool>(
      segments: {false: l10n.moreForward, true: l10n.moreReverse},
      selected: direction.reversed,
      // An empty track has no direction yet.
      onSelected: direction.canTurn
          ? (reversed) => context.read<SpotSettingsCubit>().setReversed(
              reversed: reversed,
            )
          : null,
      expanded: true,
      onCard: true,
    );
  }
}
