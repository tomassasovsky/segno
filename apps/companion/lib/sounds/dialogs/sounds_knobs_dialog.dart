import 'package:companion/pedals/board/pedal_look.dart';
import 'package:companion/pedals/board/pedal_picture.dart';
import 'package:companion/pedals/dialogs/knobs_dialog.dart';
import 'package:companion/sounds/board/spot_sound.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/dialogs/footswitch_row.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_art/pedal_art.dart';

/// Every control of a [pedal] on the board of the page.
class const SoundsKnobsDialog({required final PedalInfo pedal, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => KnobsDialog(
    pedal: pedal,
    picture: _Picture(pedal: pedal),
    knobBuilder: (context, control) => _Knob(pedal: pedal, control: control),
    settings: switch (BoardPlace.tryParse(pedal.chain)) {
      final chain? => FootswitchRow(chain: chain, slot: pedal.slot),
      null => null,
    },
    onRemove: () => context.read<SoundsCubit>().removePedal(pedal),
  );
}

class const _Picture({required final PedalInfo pedal}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    // Only what is drawn on it: it has more knobs beside it.
    final (face, isOn) = context.select<SoundsCubit, (FxStompFace?, bool)>((
      cubit,
    ) {
      final settings = cubit.state.settingsOf(pedal);
      return (pedal.face(settings), settings?.on ?? false);
    });
    return PedalSwitch(
      name: pedal.name,
      face: face,
      isOn: isOn,
      onTap: () => context.read<SoundsCubit>().switchPedal(pedal),
    );
  }
}

class const _Knob({
  required final PedalInfo pedal,
  required final PedalControl control,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final cubit = context.read<SoundsCubit>();
    final value = context.select<SoundsCubit, KnobValue?>(
      (cubit) => cubit.state.settingsOf(pedal)?.values[control.index],
    );
    return SpotSound(
      builder: (context, sound) => PedalKnob(
        control: control,
        value: value,
        color: pedal.light,
        sound: sound,
        onChanged: (setting) => cubit.turnKnob(pedal, control, setting),
        onEnd: () => cubit.releaseKnob(pedal, control),
      ),
    );
  }
}
