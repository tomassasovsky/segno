import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/board/pedal_look.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// The [control] of a [pedal] that a player reaches for first, under it on the
/// board. It is dim while the pedal is off, and turns all the same.
class const MainKnob({
  required final PedalInfo pedal,
  required final PedalControl control,

  /// Where it stands, or null until the console says it.
  required final KnobValue? value,

  /// Whether the pedal is on.
  required final bool isOn,

  /// Null is the colour of a slider that has none.
  required final Color? color,

  /// What is heard through it, or null.
  required final LoopSound? sound,

  /// Null when nobody can turn it.
  required final ValueChanged<double>? onChanged,
  required final VoidCallback onEnd,
  super.key,
}) extends StatelessWidget {
  /// From here on its texts have their own size.
  static const double _roomy = 160;

  @override
  Widget build(BuildContext context) {
    final MainKnob(:value) = this;
    return Opacity(
      opacity: isOn ? 1 : .45,
      child: LayoutBuilder(
        builder: (context, constraints) => LevelSlider(
          // Under a narrow pedal the name needs the room.
          small: constraints.maxWidth < context.scale(_roomy),
          loop: sound,
          label: control.label,
          semanticLabel: context.l10n.soundsKnobOf(control.label, pedal.name),
          color: color,
          value: value?.setting ?? control.rest,
          text: control.textOf(value),
          textAt: control.words,
          steps: control.steps,
          resetValue: control.rest,
          onChanged: value == null ? null : onChanged,
          onEnd: onEnd,
        ),
      ),
    );
  }
}
