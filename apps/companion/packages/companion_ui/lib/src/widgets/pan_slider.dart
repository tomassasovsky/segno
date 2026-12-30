import 'dart:math' as math;

import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/companion_drag.dart';
import 'package:companion_ui/src/widgets/loop_sound.dart';
import 'package:companion_ui/src/widgets/slider_motion.dart';
import 'package:companion_ui/src/widgets/slider_paint.dart';
import 'package:companion_ui/src/widgets/slider_value.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Where a track or an input lies between left and right: a thin line with a
/// mark on it, under the place as it is written.
class PanSlider extends StatelessWidget {
  /// Creates a [PanSlider].
  const new({
    required this.label,
    required this.text,
    required this.pan,
    required this.color,
    required this.onChanged,
    this.textAt,
    this.loop,
    this.alignment = Alignment.centerLeft,
    this.onStart,
    this.onEnd,
    super.key,
  });

  /// What a screen reader calls it.
  final String label;

  /// The place as it is written, such as “L32”.
  final String text;

  /// What another place would be written as, for a screen reader.
  final String Function(double pan)? textAt;

  /// From -1, left, to 1, right.
  final double pan;

  /// The colour of the line from the middle to the mark.
  final Color color;

  /// What lights it.
  final LoopSound? loop;

  /// The side that [text] is at.
  final Alignment alignment;

  /// A gesture begins.
  final VoidCallback? onStart;

  /// The gesture moved it here. Null when it cannot be moved now.
  final ValueChanged<double>? onChanged;

  /// The gesture is over.
  final VoidCallback? onEnd;

  /// How high it is here.
  static double heightOf(BuildContext context) =>
      SliderValue.heightOf(context, context.type.panValue) +
      context.sliderLook.lineBox;

  static double _panAt(double value) => value * 2 - 1;

  @override
  Widget build(BuildContext context) {
    final value = (pan + 1) / 2;
    final look = context.sliderLook;
    return CompanionDrag(
      axis: Axis.horizontal,
      value: value,
      label: label,
      text: text,
      textAt: textAt == null ? null : (value) => textAt!(_panAt(value)),
      onStart: onStart,
      onChanged: onChanged == null
          ? null
          : (value) => onChanged!(_panAt(value)),
      onEnd: onEnd,
      resetValue: .5,
      // The middle holds the finger a little.
      snap: (value) => (value - .5).abs() < .04 ? .5 : value,
      radius: look.corner,
      isFinerBeside: true,
      builder: (context, {required held}) => SliderLife(
        value: value,
        held: held,
        loop: loop,
        builder: (context, motion) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SliderValue(
              motion: motion,
              text: text,
              style: context.type.panValue,
              alignment: alignment,
            ),
            SizedBox(
              height: look.lineBox,
              child: SliderPaint(
                painter: _LinePainter(motion: motion, look: look, color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LinePainter extends SliderPainter {
  new({required super.motion, required super.look, required super.color});

  final Paint _paint = Paint();
  Size _area = Size.zero;

  @override
  void prepare(Size size) => _area = size;

  @override
  void draw(Canvas canvas) {
    final Size(:width, :height) = _area;
    final middle = Offset(width / 2, height / 2);
    final press = motion.press.value;
    final markWidth = look.lineMarkWidth + look.lineMarkWidthGrowth * press;
    final mark = Rect.fromCenter(
      center: Offset(
        clampDouble(motion.value * width, markWidth / 2, width - markWidth / 2),
        middle.dy,
      ),
      width: markWidth,
      height: look.lineMark + look.lineMarkGrowth * press,
    );
    final top = middle.dy - look.lineWidth / 2;
    final bottom = middle.dy + look.lineWidth / 2;
    final light = clampDouble(math.max(press, motion.light), 0, 1);
    final fill = look.lineFill + (1 - look.lineFill) * light;
    canvas
      ..drawRect(
        Rect.fromLTRB(0, top, width, bottom),
        _paint..color = look.line,
      )
      ..drawRect(
        Rect.fromPoints(Offset(middle.dx, top), Offset(mark.center.dx, bottom)),
        _paint..color = color.withValues(alpha: fill),
      )
      ..drawRect(
        Rect.fromCenter(
          center: middle,
          width: look.lineMiddleWidth,
          height: look.lineMiddleMark,
        ),
        _paint..color = look.mark,
      )
      ..drawRRect(
        RRect.fromRectAndRadius(mark, Radius.circular(look.lineMarkCorner)),
        _paint..color = look.edge,
      );
  }
}
