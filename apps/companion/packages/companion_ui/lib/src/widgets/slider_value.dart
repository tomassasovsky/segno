import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/slider_motion.dart';
import 'package:flutter/widgets.dart';

/// The value of a slider as it is written. It grows under a finger, away from
/// the side it stands at, and takes no more room for it.
class SliderValue extends StatelessWidget {
  /// Creates a [SliderValue].
  const new({
    required this.motion,
    required this.text,
    required this.style,
    this.alignment = Alignment.centerLeft,
    super.key,
  });

  /// How the slider stands.
  final SliderMotion motion;

  /// The value.
  final String text;

  /// How it is written.
  final TextStyle style;

  /// The side it stands at.
  final Alignment alignment;

  /// How high a line of [style] is here.
  static double heightOf(BuildContext context, TextStyle style) =>
      (MediaQuery.textScalerOf(context).scale(style.fontSize!) * style.height!)
          .ceilToDouble();

  @override
  Widget build(BuildContext context) {
    final growth = context.sliderLook.textGrowth;
    return ListenableBuilder(
      listenable: motion.press,
      builder: (context, child) => Transform.scale(
        scale: 1 + growth * motion.press.value,
        alignment: Alignment(alignment.x, .2),
        child: child,
      ),
      child: RepaintBoundary(
        child: SizedBox(
          height: heightOf(context, style),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: alignment,
            child: Text(text, style: style.copyWith(color: context.colors.ink)),
          ),
        ),
      ),
    );
  }
}
