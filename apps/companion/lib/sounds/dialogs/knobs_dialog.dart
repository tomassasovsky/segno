import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/board/pedal_look.dart';
import 'package:companion/sounds/board/pedal_picture.dart';
import 'package:companion/sounds/board/spot_sound.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/dialogs/dialog_scroll.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_art/pedal_art.dart';

/// Every control of [pedal], its switch, and the button that takes it off the
/// board.
class const KnobsDialog({required final PedalInfo pedal, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final controls = TileRows(
      count: pedal.controls.length,
      tileWidth: scale(140),
      rowGap: scale(18),
      builder: (context, index) => Align(
        // No wider than its ring, also with a long name: a finger beside it
        // scrolls.
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: scale(132),
          child: PedalKnob(pedal: pedal, control: pedal.controls[index]),
        ),
      ),
    );
    return CompanionDialog(
      title: pedal.name,
      closeLabel: l10n.close,
      scrolls: false,
      actions: [
        CompanionButton(
          label: l10n.soundsRemove,
          icon: CompanionIcons.remove,
          ground: CompanionButtonGround.raised,
          onPressed: () {
            context.read<SoundsCubit>().removePedal(pedal);
            Navigator.pop(context);
          },
        ),
      ],
      child: context.isWide
          ? ConstrainedBox(
              constraints: BoxConstraints(minHeight: scale(340)),
              child: Row(
                spacing: scale(22),
                children: [
                  SizedBox(
                    width: scale(210),
                    child: Center(
                      heightFactor: 1,
                      child: _Picture(pedal: pedal, height: scale(385)),
                    ),
                  ),
                  Expanded(child: DialogScroll(slivers: [controls])),
                ],
              ),
            )
          : DialogScroll(
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(bottom: scale(22)),
                    child: Center(
                      child: _Picture(pedal: pedal, height: scale(180)),
                    ),
                  ),
                ),
                controls,
              ],
            ),
    );
  }
}

/// The pedal itself. A tap switches it.
class const _Picture({
  required final PedalInfo pedal,

  /// The most height it takes.
  required final double height,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    // Only what is drawn on it: it has more knobs beside it.
    final (face, isOn) = context.select<SoundsCubit, (FxStompFace?, bool)>((
      cubit,
    ) {
      final settings = cubit.state.settingsOf(pedal);
      return (pedal.face(settings), settings?.on ?? false);
    });
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: height),
      child: AspectRatio(
        aspectRatio: pedal.faceKind.size.aspectRatio,
        child: PedalSwitch(
          name: pedal.name,
          face: face,
          isOn: isOn,
          onTap: () => context.read<SoundsCubit>().switchPedal(pedal),
        ),
      ),
    );
  }
}

/// One [control] of a [pedal], in the colours of the pedal.
class const PedalKnob({
  required final PedalInfo pedal,
  required final PedalControl control,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final cubit = context.read<SoundsCubit>();
    final value = context.select<SoundsCubit, KnobValue?>(
      (cubit) => cubit.state.settingsOf(pedal)?.values[control.index],
    );
    return SpotSound(
      builder: (context, sound) => CompanionKnob(
        loop: sound,
        label: control.label,
        value: value?.setting ?? control.rest,
        text: control.textOf(value),
        textAt: control.words,
        steps: control.steps,
        color: pedal.light ?? context.colors.noTrack,
        resetValue: control.rest,
        onChanged: value == null
            ? null
            : (setting) => cubit.turnKnob(pedal, control, setting),
        onEnd: () => cubit.releaseKnob(pedal, control),
      ),
    );
  }
}
