import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/board/pedal_look.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The [control] of a [pedal] that a player reaches for first, under it on the
/// board. It is dim while the pedal is off, and turns all the same.
class const MainKnob({
  required final PedalInfo pedal,
  required final PedalControl control,
  required final Color color,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final cubit = context.read<SoundsCubit>();
    final (value, isOn) = context.select<SoundsCubit, (KnobValue?, bool)>((
      cubit,
    ) {
      final settings = cubit.state.settingsOf(pedal);
      return (settings?.values[control.index], settings?.on ?? false);
    });
    final choices = control.choices;
    return Opacity(
      opacity: isOn ? 1 : .45,
      child: LevelSlider(
        small: true,
        label: control.label,
        semanticLabel: context.l10n.soundsKnobOf(control.label, pedal.name),
        color: color,
        value: value?.setting ?? control.rest,
        text: value == null
            ? '–'
            : control.textAt(value.setting, text: value.text),
        textAt: choices == null
            ? null
            : (setting) => control.textAt(setting, text: ''),
        steps: choices == null || choices.length < 2 ? null : choices.length,
        resetValue: control.rest,
        onChanged: value == null
            ? null
            : (setting) => cubit.turnKnob(pedal, control, setting),
        onEnd: () => cubit.releaseKnob(pedal, control),
      ),
    );
  }
}
