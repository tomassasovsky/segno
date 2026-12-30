import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/companion_drag.dart';
import 'package:material_ui/material_ui.dart';

/// A knob of a pedal, with its value over it and its name under it. A finger
/// turns it up and down.
class CompanionKnob extends StatelessWidget {
  /// Creates a [CompanionKnob].
  const new({
    required this.label,
    required this.text,
    required this.value,
    required this.color,
    required this.onChanged,
    this.textAt,
    this.cap,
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

  /// The colour of the knob's cap. A dark one when null.
  final Color? cap;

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
    final scale = context.scale;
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
      radius: context.spacing.tileCorner,
      isFinerBeside: true,
      builder: (context, {required held}) => Padding(
        padding: EdgeInsets.symmetric(vertical: scale(4)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(text, style: type.stepped),
            ),
            SizedBox(height: scale(2)),
            CustomPaint(
              size: Size.square(scale(132)),
              painter: _KnobPainter(
                value: value,
                color: color,
                cap: cap,
                ring: context.colors.ring,
              ),
            ),
            SizedBox(height: scale(2)),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                style: type.label.copyWith(color: context.colors.sub),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class const _KnobPainter({
  required final double value,
  required final Color color,
  required final Color? cap,
  required final Color ring,
}) extends CustomPainter {
  /// The value runs from half past seven to half past four.
  static const double _sweep = math.pi * 1.5;

  @override
  void paint(Canvas canvas, Size size) {
    // Drawn on a square of 148 around its middle.
    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2)
      ..scale(size.width / 148);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8
      ..strokeCap = StrokeCap.round;
    final around = Rect.fromCircle(center: Offset.zero, radius: 66);
    const start = math.pi / 2 + (math.pi * 2 - _sweep) / 2;
    canvas
      ..drawArc(around, start, _sweep, false, line..color = ring)
      ..drawArc(
        around,
        start,
        // A dot at the very bottom, as the drawing has it.
        math.max(.001, _sweep * value),
        false,
        line..color = color,
      )
      ..drawCircle(
        Offset.zero,
        50,
        _shine(50, const [Color(0xFF3B4048), Color(0xFF121418)]),
      );
    if (cap case final cap?) {
      canvas.drawCircle(Offset.zero, 32, Paint()..color = cap);
    } else {
      canvas.drawCircle(
        Offset.zero,
        37,
        _shine(37, const [
          Color(0xFF4D535D),
          Color(0xFF262A30),
          Color(0xFF16181C),
        ]),
      );
    }
    canvas
      ..rotate(_sweep * (value - .5))
      ..drawLine(
        Offset(0, cap == null ? -44 : -46),
        Offset(0, cap == null ? -22 : -20),
        Paint()
          ..color = const Color(0xFFF4F6F8)
          ..strokeWidth = 7
          ..strokeCap = StrokeCap.round,
      )
      ..restore();
  }

  /// Light from the upper left on something round.
  Paint _shine(double radius, List<Color> colors) => Paint()
    ..shader = ui.Gradient.radial(
      Offset(-.24 * radius, -.4 * radius),
      radius * 1.6,
      colors,
      [for (var i = 0; i < colors.length; i++) i / (colors.length - 1)],
    );

  @override
  bool shouldRepaint(_KnobPainter oldDelegate) =>
      value != oldDelegate.value ||
      color != oldDelegate.color ||
      cap != oldDelegate.cap;
}
