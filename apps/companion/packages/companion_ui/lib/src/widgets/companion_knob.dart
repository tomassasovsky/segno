import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/companion_drag.dart';
import 'package:companion_ui/src/widgets/loop_sound.dart';
import 'package:companion_ui/src/widgets/slider_dial.dart';
import 'package:companion_ui/src/widgets/slider_motion.dart';
import 'package:companion_ui/src/widgets/slider_value.dart';
import 'package:material_ui/material_ui.dart';

/// A control of a pedal: a flat ring with its value in it and its name under
/// it. A finger turns it up and down.
class CompanionKnob extends StatelessWidget {
  /// Creates a [CompanionKnob].
  const new({
    required this.label,
    required this.text,
    required this.value,
    required this.color,
    required this.onChanged,
    this.textAt,
    this.loop,
    this.steps,
    this.onStart,
    this.onEnd,
    this.resetValue,
    super.key,
  });

  /// Its name.
  final String label;

  /// The value as it is written.
  final String text;

  /// What another value would be written as, for a screen reader.
  final String Function(double value)? textAt;

  /// Where it is, 0 to 1.
  final double value;

  /// The colour of the ring: that of the pedal's light.
  final Color color;

  /// What lights it.
  final LoopSound? loop;

  /// The choices it stops at, evenly from 0 to 1. Null when it has none.
  final int? steps;

  /// A gesture begins.
  final VoidCallback? onStart;

  /// The gesture turned it to this value. Null when it cannot be turned now.
  final ValueChanged<double>? onChanged;

  /// The gesture is over.
  final VoidCallback? onEnd;

  /// What a double tap sets it to.
  final double? resetValue;

  @override
  Widget build(BuildContext context) {
    final look = context.sliderLook;
    final type = context.type;
    return CompanionDrag(
      axis: Axis.vertical,
      value: value,
      label: label,
      text: text,
      textAt: textAt,
      steps: steps,
      onStart: onStart,
      onChanged: onChanged,
      onEnd: onEnd,
      resetValue: resetValue,
      radius: look.corner,
      isFinerBeside: true,
      builder: (context, {required held}) => SliderLife(
        value: value,
        held: held,
        loop: loop,
        builder: (context, motion) => Padding(
          padding: EdgeInsets.symmetric(vertical: context.scale(4)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox.square(
                dimension: look.dial,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    SliderDial(
                      motion: motion,
                      color: color,
                      thickness: look.dialRing,
                    ),
                    Padding(
                      padding: EdgeInsets.all(look.dialRing + look.gap),
                      child: Center(
                        child: SliderValue(
                          motion: motion,
                          text: text,
                          style: type.sliderValue,
                          alignment: Alignment.center,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  style: type.sliderName.copyWith(color: context.colors.ink),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
