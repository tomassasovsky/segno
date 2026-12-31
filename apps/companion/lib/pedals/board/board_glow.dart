import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// A little light in the [color] of the page behind a board.
class const BoardGlow({
  required final Color color,
  required final Widget child,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _GlowPainter(color), child: child);
}

class const _GlowPainter(final Color color) extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas
      ..save()
      ..translate(size.width * .5, size.height * .46)
      ..scale(size.width * .5, size.height * .46)
      ..drawCircle(
        Offset.zero,
        1,
        Paint()
          ..shader = ui.Gradient.radial(Offset.zero, 1, [
            color.withValues(alpha: .15),
            color.withValues(alpha: 0),
          ]),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_GlowPainter oldDelegate) => color != oldDelegate.color;
}
