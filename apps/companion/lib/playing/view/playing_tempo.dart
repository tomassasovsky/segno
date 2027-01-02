import 'package:companion/l10n/l10n.dart';
import 'package:companion/playing/cubit/transport_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The tempo: one step at a time, or tapped along. When it cannot change, a
/// lock and who holds it.
class const PlayingTempo({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final transport = context.read<TransportCubit>();
    final (tempo, lock, isThere) = context
        .select<TransportCubit, (int?, TempoLock?, bool)>(
          (cubit) =>
              (cubit.state.tempo, cubit.state.tempoLock, cubit.state.isThere),
        );
    final value = tempo == null ? '–' : '$tempo';
    final spoken = tempo == null ? l10n.playingNoTempo : l10n.tempo(tempo);
    if (lock != null) {
      return _LockedTempo(
        value: value,
        spoken: spoken,
        reason: switch (lock) {
          TempoLock.loops => l10n.playingTempoLoops,
          TempoLock.otherDevice => l10n.playingTempoOther,
        },
      );
    }
    final canStepDown = tempo == null || tempo > TransportState.minTempo;
    final canStepUp = tempo == null || tempo < TransportState.maxTempo;
    return CompanionStepper(
      value: value,
      caption: l10n.playingTap,
      lessLabel: l10n.playingSlower,
      moreLabel: l10n.playingFaster,
      valueLabel: '$spoken. ${l10n.playingTapLabel}',
      onLess: isThere && canStepDown ? transport.slower : null,
      onMore: isThere && canStepUp ? transport.faster : null,
      onValue: isThere ? transport.tapTempo : null,
    );
  }
}

/// It takes the room of the stepper, so nothing beside it moves.
class const _LockedTempo({
  required final String value,
  required final String spoken,
  required final String reason,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final wide = context.isWide;
    return Semantics(
      container: true,
      label: '$spoken. $reason',
      excludeSemantics: true,
      child: SizedBox(
        width: scale(wide ? 154 : 158),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: scale(6),
                children: [
                  CompanionIcon(
                    CompanionIcons.locked,
                    size: scale(16),
                    color: colors.sub,
                    stroke: 2.2,
                  ),
                  Text(
                    value,
                    style: context.type.stepped.copyWith(
                      color: colors.sub,
                      fontSize: scale(20),
                      height: 1.05,
                    ),
                  ),
                ],
              ),
              Text(
                reason,
                style: context.type.caption.copyWith(
                  color: colors.dim,
                  fontWeight: FontWeight.w600,
                  height: 1.15,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
