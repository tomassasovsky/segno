import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Whose board shows and what sound it has, with what silences the input or
/// its pedals.
class const SoundsHeader({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SoundsCubit>();
    final (name, isInput, isMuted, hasPedals, areOff) = context
        .select<SoundsCubit, (String, bool, bool, bool, bool)>(
          (cubit) => (
            cubit.state.name ?? '',
            cubit.state.input != null,
            cubit.state.input?.muted ?? false,
            cubit.state.knobs?.pedals.isNotEmpty ?? false,
            cubit.state.areEffectsOff,
          ),
        );
    final isWide = context.isWide;
    return Wrap(
      // Large words go on in a second line.
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      runSpacing: 4,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // On a phone the strip and the start of the cable say it.
            if (isWide)
              Flexible(
                child: Padding(
                  padding: EdgeInsets.only(left: 4, right: context.scale(12)),
                  child: Semantics(
                    header: true,
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.type.page.copyWith(
                        color: context.colors.ink,
                      ),
                    ),
                  ),
                ),
              )
            else
              Semantics(
                header: true,
                label: name,
                child: const SizedBox.square(dimension: 1),
              ),
            const Flexible(child: _SoundName()),
          ],
        ),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            if (isInput)
              CompanionButton(
                label: isMuted ? l10n.trackMuted : l10n.soundsMute,
                on: isMuted,
                onPressed: cubit.switchMute,
              ),
            if (hasPedals)
              CompanionButton(
                // On a phone only its ground says it: longer words would push
                // the board down.
                label: areOff && isWide
                    ? l10n.soundsEffectsAreOff
                    : l10n.soundsEffectsOff,
                icon: isWide ? CompanionIcons.power : null,
                on: areOff,
                onPressed: cubit.switchEffects,
              ),
          ],
        ),
      ],
    );
  }
}

/// The name of the ready sound, on the ground of the button it becomes when
/// there are sounds to choose from.
class const _SoundName() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = context.select<SoundsCubit, String?>(
      (cubit) => switch (cubit.state.board) {
        null => null,
        BoardInfo(sound: BoardSound(:final name?)) => name,
        BoardInfo(:final runs) when runs.any((run) => run.pedals.isNotEmpty) =>
          l10n.soundsOwn,
        _ => l10n.soundsNone,
      },
    );
    if (name == null) return const SizedBox.shrink();
    final scale = context.scale;
    final isWide = context.isWide;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.card,
        borderRadius: BorderRadius.circular(context.spacing.pill),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: scale(isWide ? 48 : 44)),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: scale(isWide ? 20 : 15)),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.type.button.copyWith(
                color: context.colors.label,
                fontSize: isWide ? null : scale(15),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
