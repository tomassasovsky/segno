import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/dialogs/pick_sound_dialog.dart';
import 'package:companion/sounds/dialogs/show_sounds_dialog.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Whose board shows and what sound it has, with what silences the input or
/// its pedals.
class const SoundsHeader({super.key}) extends StatelessWidget {
  /// Up to this width the words need the room of the pictures.
  static const double _iconWidth = 1290;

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
            // On a phone there is only room for the way to the outputs of this
            // one, under the speaker.
            if (isWide)
              OutputsButton(hasIcon: MediaQuery.widthOf(context) > _iconWidth),
          ],
        ),
      ],
    );
  }
}

/// The name of the ready sound. A tap chooses another.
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
        _ => l10n.soundsChoose,
      },
    );
    if (name == null) return const SizedBox.shrink();
    final hasSounds = context.select<SoundsCubit, bool>(
      (cubit) => cubit.state.shelf != null,
    );
    return CompanionPill(
      label: name,
      onPressed: hasSounds
          ? () => showSoundsDialog(context, const PickSoundDialog())
          : null,
    );
  }
}
