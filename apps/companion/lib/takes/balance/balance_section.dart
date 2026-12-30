import 'dart:typed_data';

import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/balance/track_faders.dart';
import 'package:companion/takes/cubit/balance_cubit.dart';
import 'package:companion/takes/cubit/listening_cubit.dart';
import 'package:companion/takes/cubit/takes_cubit.dart';
import 'package:companion/takes/view/take_notes.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:takes_repository/takes_repository.dart';

/// A fader for each track of a take, or what is needed to have them.
class const BalanceSection({
  /// The take whose tracks they are.
  required final Take listened,

  /// Gets the tracks. Null when they are here or cannot come.
  required final VoidCallback? onDownload,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final state = context.watch<BalanceCubit>().state;
    final take = state.take;
    final isPlaying = context.select<ListeningCubit, bool>(
      (cubit) => cubit.state.isPlaying,
    );
    final listening = context.read<ListeningCubit>();
    final hasFaders = take != null && take.tracks.isNotEmpty;
    if (!hasFaders && !state.isUnreadable && onDownload == null) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: scale(8),
      children: [
        Row(
          children: [
            const Expanded(child: BalanceTitle()),
            if (hasFaders) _AsItWas(balance: state.balance),
          ],
        ),
        if (state.isUnreadable)
          TakeNote(l10n.takesUnreadable)
        else if (hasFaders)
          TrackFaders(
            edit: take,
            sounds: [
              // A take that does not play has no place to show.
              if (isPlaying)
                for (final picture in state.pictures ?? const <Uint8List>[])
                  LoopSound(
                    peaks: picture,
                    position: () => listened.placeOf(listening.state.position),
                    isPlaying: true,
                    repeats: false,
                  ),
            ],
            gains: [
              for (var track = 0; track < take.tracks.length; track++)
                state.gainOf(track),
            ],
            onChanged: context.read<BalanceCubit>().turn,
          )
        else ...[
          Text(
            l10n.takesBalanceNeeds,
            style: context.type.label.copyWith(color: context.colors.sub),
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CompanionButton(
              label: l10n.takesDownload,
              icon: CompanionIcons.download,
              ground: CompanionButtonGround.raised,
              onPressed: onDownload,
            ),
          ),
        ],
      ],
    );
  }
}

/// The title over the faders.
class const BalanceTitle({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(
      context.l10n.takesBalance,
      style: context.type.button.copyWith(
        fontSize: context.scale(20),
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class const _AsItWas({required final TakeBalance balance})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<BalanceCubit>();
    return CompanionButton(
      label: l10n.takesAsItWas,
      onPressed: balance.isAsPlayed
          ? null
          : () {
              cubit.put(const TakeBalance());
              CompanionToasts.of(context).show(
                l10n.takesBackToHowItWas,
                action: l10n.undo,
                onAction: () => cubit.put(balance),
              );
            },
    );
  }
}
