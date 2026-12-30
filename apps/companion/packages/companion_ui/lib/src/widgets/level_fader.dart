import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/companion_drag.dart';
import 'package:companion_ui/src/widgets/loop_sound.dart';
import 'package:companion_ui/src/widgets/slider_block.dart';
import 'package:companion_ui/src/widgets/slider_motion.dart';
import 'package:companion_ui/src/widgets/slider_value.dart';
import 'package:material_ui/material_ui.dart';

/// The level of a track, as large as the room it is given: a flat block with
/// the level over it, and the loop of the track running through its edge.
class LevelFader extends StatelessWidget {
  /// Creates a [LevelFader].
  const new({
    required this.axis,
    required this.label,
    required this.text,
    required this.number,
    required this.value,
    required this.color,
    required this.onChanged,
    this.textAt,
    this.muted = false,
    this.loop,
    this.onStart,
    this.onEnd,
    this.resetValue,
    super.key,
  });

  /// Up on a wide screen, to the right on a phone.
  final Axis axis;

  /// What a screen reader calls it.
  final String label;

  /// The level as a screen reader says it.
  final String text;

  /// The level as it is written over the block, without its unit.
  final String number;

  /// What another level would be written as, for a screen reader.
  final String Function(double value)? textAt;

  /// Where it is, 0 to 1.
  final double value;

  /// The colour of the track.
  final Color color;

  /// Whether the track is muted, which takes its colour away.
  final bool muted;

  /// What is heard of the track, or null when there is no picture of it.
  final LoopSound? loop;

  /// A gesture begins.
  final VoidCallback? onStart;

  /// The gesture turned it to this level. Null when it cannot be turned now.
  final ValueChanged<double>? onChanged;

  /// The gesture is over.
  final VoidCallback? onEnd;

  /// What a double tap sets it to. One that stands has a line there.
  final double? resetValue;

  /// How high one that lies is with a whole block.
  static double lyingHeightOf(BuildContext context) =>
      _leadOf(context, Axis.horizontal) + context.sliderLook.block;

  /// How low one that lies may get: a finger still hits all of it.
  static double leastLyingHeightOf(BuildContext context) =>
      _leadOf(context, Axis.horizontal) + context.sliderLook.leastBlock;

  static TextStyle _styleOf(BuildContext context, Axis axis) =>
      axis == Axis.vertical
      ? context.type.faderValue
      : context.type.sliderValue;

  static double _gapOf(BuildContext context, Axis axis) => axis == Axis.vertical
      ? context.sliderLook.faderGap
      : context.sliderLook.gap / 2;

  /// How much the level and its distance take of the height.
  static double _leadOf(BuildContext context, Axis axis) =>
      SliderValue.heightOf(context, _styleOf(context, axis)) +
      _gapOf(context, axis);

  @override
  Widget build(BuildContext context) {
    final stands = axis == Axis.vertical;
    return CompanionDrag(
      axis: axis,
      value: value,
      label: label,
      text: text,
      textAt: textAt,
      onStart: onStart,
      onChanged: onChanged,
      onEnd: onEnd,
      resetValue: resetValue,
      radius: context.sliderLook.corner,
      lead: stands ? _leadOf(context, axis) : 0,
      isFinerBeside: true,
      builder: (context, {required held}) => SliderLife(
        value: value,
        held: held,
        loop: loop,
        isLevel: true,
        builder: (context, motion) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: _gapOf(context, axis),
          children: [
            SliderValue(
              motion: motion,
              text: number,
              style: _styleOf(context, axis),
              alignment: stands ? Alignment.centerLeft : Alignment.centerRight,
            ),
            Expanded(
              child: SliderBlock(
                motion: motion,
                axis: axis,
                color: muted ? context.colors.muted : color,
                markAt: stands ? resetValue : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
