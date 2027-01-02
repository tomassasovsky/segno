import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/board/board_speaker.dart';
import 'package:companion/pedals/board/moving_board.dart';
import 'package:companion/pedals/board/pedal_look.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// Pedals on the cable from where it comes from to the speaker, each with the
/// control a player reaches for first under it.
///
/// Its owner makes what a finger turns, so that this is not built again with
/// each move of it.
class const PedalBoard({
  required final Size size,
  required final List<PedalInfo> pedals,
  required final CompanionIcons sourceIcon,
  required final String sourceName,
  required final Widget speaker,
  required final SpeakerSizes speakerSizes,
  required final Color color,

  /// Whether the music plays.
  required final bool isRunning,

  /// Makes a pedal.
  required final Widget Function(
    BuildContext context,
    PedalInfo pedal, {
    required bool isLifted,
  })
  pedalBuilder,

  /// Makes the control under a pedal.
  required final Widget Function(
    BuildContext context,
    PedalInfo pedal,
    PedalControl control,
  )
  knobBuilder,

  /// The pedal was put where `to` of the others stand before it. Null when
  /// they stay as they are.
  required final void Function(PedalInfo pedal, int to)? onMove,

  /// Adds a pedal at the end. The button is not there without it.
  final VoidCallback? onAdd,

  /// Shows every knob of a pedal. The button under each is not there without
  /// it.
  final ValueChanged<PedalInfo>? onAllKnobs,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final sliderHeight = LevelSlider.heightOf(context);
    return MovingBoard(
      size: size,
      pedals: [
        for (final pedal in pedals) (id: pedal.slot, kind: pedal.faceKind),
      ],
      sourceIcon: sourceIcon,
      sourceName: sourceName,
      speaker: speaker,
      speakerSizes: speakerSizes,
      // The slider, and the button under it.
      under: sliderHeight + context.scale(42),
      color: color,
      isRunning: isRunning,
      add: switch (onAdd) {
        final onAdd? => _AddPedal(
          isAlone: pedals.isEmpty,
          color: color,
          onTap: onAdd,
        ),
        null => null,
      },
      onMove: switch (onMove) {
        final onMove? => (from, to) => onMove(pedals[from], to),
        null => null,
      },
      pedalBuilder: (context, index, {required isLifted}) =>
          pedalBuilder(context, pedals[index], isLifted: isLifted),
      knobBuilder: (context, index) => _UnderPedal(
        pedal: pedals[index],
        sliderHeight: sliderHeight,
        knobBuilder: knobBuilder,
        onAllKnobs: onAllKnobs,
      ),
    );
  }
}

/// What a pedal has under it: the control a player reaches for first, and the
/// button that shows them all.
class const _UnderPedal({
  required final PedalInfo pedal,
  required final double sliderHeight,
  required final Widget Function(
    BuildContext context,
    PedalInfo pedal,
    PedalControl control,
  )
  knobBuilder,
  required final ValueChanged<PedalInfo>? onAllKnobs,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Column(
    children: [
      if (pedal.mainControl case final control?)
        SizedBox(
          height: sliderHeight,
          child: knobBuilder(context, pedal, control),
        ),
      if (onAllKnobs case final onAllKnobs?)
        CompanionTap(
          onTap: () => onAllKnobs(pedal),
          label: context.l10n.soundsEveryKnob(pedal.name),
          radius: context.spacing.pill,
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                context.l10n.soundsAllKnobs,
                style: context.type.small.copyWith(color: context.colors.dim),
              ),
            ),
          ),
        ),
    ],
  );
}

/// The button at the end of the pedals, which is where they start when there
/// are none.
class const _AddPedal({
  required final bool isAlone,
  required final Color color,
  required final VoidCallback onTap,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final words = context.l10n.soundsAddPedal;
    if (!isAlone) {
      return CompanionTap(
        onTap: onTap,
        label: words,
        radius: context.spacing.pill,
        ground: context.colors.raised,
        child: Center(
          child: CompanionIcon(
            CompanionIcons.add,
            size: 22,
            color: context.colors.ink,
          ),
        ),
      );
    }
    return CompanionTap(
      onTap: onTap,
      label: words,
      radius: 18,
      child: DashedBox(
        radius: 18,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 10,
          children: [
            CompanionIcon(CompanionIcons.add, size: 30, color: color),
            Text(
              words,
              textAlign: TextAlign.center,
              style: context.type.button.copyWith(color: context.colors.sub),
            ),
          ],
        ),
      ),
    );
  }
}
