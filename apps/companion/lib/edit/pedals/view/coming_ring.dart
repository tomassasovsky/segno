import 'dart:math' as math;

import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// A small ring that closes while a new sound comes.
class const ComingRing({
  /// How much of it is here, 0 to 1. Null while nothing comes.
  required final double? progress,
  required final Color color,
  super.key,
}) extends StatelessWidget {
  /// Something of it shows from the start.
  static const double _least = .04;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(context.scale(16)),
    painter: _RingPainter(part: progress?.clamp(_least, 1) ?? 0, color: color),
  );
}

class const _RingPainter({
  required final double part,
  required final Color color,
}) extends CustomPainter {
  /// On a square of 16.
  static const double _radius = 6.5;
  static const double _width = 2.4;

  @override
  void paint(Canvas canvas, Size size) {
    final unit = size.width / 16;
    final rect = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: _radius * unit,
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = _width * unit;
    canvas.drawOval(rect, paint..color = color.withValues(alpha: .28));
    if (part == 0) return;
    canvas.drawArc(
      rect,
      -math.pi / 2,
      part * 2 * math.pi,
      false,
      paint..color = color,
    );
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      part != oldDelegate.part || color != oldDelegate.color;
}
