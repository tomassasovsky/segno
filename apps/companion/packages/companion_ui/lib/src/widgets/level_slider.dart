import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/companion_drag.dart';
import 'package:companion_ui/src/widgets/loop_sound.dart';
import 'package:companion_ui/src/widgets/slider_block.dart';
import 'package:companion_ui/src/widgets/slider_motion.dart';
import 'package:companion_ui/src/widgets/slider_value.dart';
import 'package:material_ui/material_ui.dart';

/// A slider that lies: a flat block with its name and its value over it. All
/// of it turns the value.
class LevelSlider extends StatelessWidget {
  /// Creates a [LevelSlider].
  const new({
    required this.label,
    required this.text,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
    this.textAt,
    this.color,
    this.loop,
    this.isLevel = false,
    this.fromMiddle = false,
    this.small = false,
    this.onStart,
    this.onEnd,
    this.resetValue,
    this.steps,
    this.snap,
    super.key,
  });

  /// Its name, over the block.
  final String label;

  /// What a screen reader calls it, when [label] alone does not say whose it
  /// is.
  final String? semanticLabel;

  /// The value as it is written.
  final String text;

  /// What another value would be written as, for a screen reader.
  final String Function(double value)? textAt;

  /// Where it is, 0 to 1.
  final double value;

  /// The colour of its fill. That of what belongs to no track when null.
  final Color? color;

  /// What it moves with while the music plays.
  final LoopSound? loop;

  /// Whether it is the level of [loop], and shows it.
  final bool isLevel;

  /// Whether the fill starts in the middle.
  final bool fromMiddle;

  /// Whether its texts are small, where it is narrow.
  final bool small;

  /// A gesture begins.
  final VoidCallback? onStart;

  /// The gesture turned it to this value. Null when it cannot be turned now.
  final ValueChanged<double>? onChanged;

  /// The gesture is over.
  final VoidCallback? onEnd;

  /// What a double tap sets it to.
  final double? resetValue;

  /// The choices it stops at, evenly from 0 to 1.
  final int? steps;

  /// Moves a value a finger is near to where it belongs, such as the middle.
  /// The keys and a screen reader step past it.
  final double Function(double value)? snap;

  /// How high it is here, unless it is small.
  static double heightOf(BuildContext context) =>
      SliderValue.heightOf(context, context.type.sliderValue) +
      context.sliderLook.gap +
      context.sliderLook.block;

  @override
  Widget build(BuildContext context) {
    final type = context.type;
    final look = context.sliderLook;
    final size = small ? type.small.fontSize : null;
    return CompanionDrag(
      axis: Axis.horizontal,
      value: value,
      label: semanticLabel ?? label,
      text: text,
      textAt: textAt,
      onStart: onStart,
      onChanged: onChanged,
      onEnd: onEnd,
      resetValue: resetValue,
      steps: steps,
      snap: snap,
      radius: look.corner,
      isFinerBeside: true,
      builder: (context, {required held}) => SliderLife(
        value: value,
        held: held,
        loop: loop,
        isLevel: isLevel,
        builder: (context, motion) => Column(
          mainAxisSize: MainAxisSize.min,
          spacing: look.gap,
          children: [
            Row(
              spacing: small ? look.gap : look.gap * 1.75,
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    heightFactor: 1,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        style: type.sliderName.copyWith(
                          color: context.colors.ink,
                          fontSize: size,
                        ),
                      ),
                    ),
                  ),
                ),
                SliderValue(
                  motion: motion,
                  text: text,
                  style: type.sliderValue.copyWith(fontSize: size),
                  alignment: Alignment.centerRight,
                ),
              ],
            ),
            SizedBox(
              height: look.block,
              child: SliderBlock(
                motion: motion,
                axis: Axis.horizontal,
                color: color ?? context.colors.noTrack,
                fromMiddle: fromMiddle,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
