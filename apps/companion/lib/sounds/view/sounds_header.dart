import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/sounds/board/spot_look.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/dialogs/pick_sound_dialog.dart';
import 'package:companion/sounds/dialogs/show_sounds_dialog.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Whether the mute is on, whether it can be changed, and whether a phone has
/// room for it.
typedef _Mute = ({bool isOn, bool isFree, bool isOnPhone});

/// Whose board shows and what sound it has, with what silences it or its
/// pedals.
class const SoundsHeader({super.key}) extends StatelessWidget {
  /// Up to this width the words need the room of the pictures.
  static const double _iconWidth = 1290;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SoundsCubit>();
    final (name, mute, isSolo, hasPedals, areOff) = context
        .select<SoundsCubit, (String, _Mute?, bool?, bool, bool)>(
          (cubit) => (
            cubit.state.nameIn(l10n),
            switch (cubit.state) {
              SoundsState(:final input?) => (
                isOn: input.muted,
                isFree: true,
                isOnPhone: true,
              ),
              SoundsState(:final track?) => (
                isOn: track.isMutedByPlayer,
                isFree: track.canMute,
                isOnPhone: false,
              ),
              SoundsState(:final output?) => (
                isOn: output.mix.muted,
                isFree: true,
                isOnPhone: true,
              ),
              _ => null,
            },
            cubit.state.isSolo,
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
            // A phone has no room for what a track has more than the others.
            if (isWide && isSolo != null)
              CompanionButton(
                label: l10n.soundsSolo,
                on: isSolo,
                onPressed: cubit.switchSolo,
              ),
            if (mute case (:final isOn, :final isFree, :final isOnPhone)?
                when isWide || isOnPhone)
              CompanionButton(
                label: isOn ? l10n.trackMuted : l10n.soundsMute,
                on: isOn,
                onPressed: isFree ? cubit.switchMute : null,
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
