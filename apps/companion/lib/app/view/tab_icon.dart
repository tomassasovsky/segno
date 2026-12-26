import 'package:companion/app/view/app_tab.dart';
import 'package:flutter/widgets.dart';

/// A tab's picture, drawn on a grid of 24.
class const TabIcon(final AppTab tab, {required final Color color, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(23),
    painter: _TabIconPainter(tab, color),
  );
}

class const _TabIconPainter(final AppTab tab, final Color color)
    extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    // A filled shape has its line too.
    final solid = Paint()..color = color;
    void dot(double x, double y, double r) => canvas
      ..drawCircle(Offset(x, y), r, solid)
      ..drawCircle(Offset(x, y), r, line);
    void ring(double x, double y, double r) =>
        canvas.drawCircle(Offset(x, y), r, line);
    void segment(double x1, double y1, double x2, double y2) =>
        canvas.drawLine(Offset(x1, y1), Offset(x2, y2), line);
    RRect box(double x, double y, double w, double h, double r) =>
        RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(r));

    switch (tab) {
      case AppTab.mix:
        for (final (x, y) in const [(6.0, 9.0), (12.0, 15.0), (18.0, 7.0)]) {
          segment(x, 4, x, 20);
          dot(x, y, 2.4);
        }
      case AppTab.sounds:
        canvas.drawRRect(box(5, 3, 14, 18, 2.5), line);
        dot(9.5, 8, 1.5);
        dot(14.5, 8, 1.5);
        ring(12, 16, 2.2);
      case AppTab.beat:
        for (final (x, y, on) in const [
          (3.5, 3.5, false),
          (13.5, 3.5, true),
          (3.5, 13.5, true),
          (13.5, 13.5, false),
        ]) {
          final pad = box(x, y, 7, 7, 1.8);
          if (on) canvas.drawRRect(pad, solid);
          canvas.drawRRect(pad, line);
        }
      case AppTab.words:
        canvas.drawRect(const Rect.fromLTRB(4, 5, 20, 16), line);
        segment(12, 16, 12, 20);
        segment(8, 20, 16, 20);
        segment(7.5, 9, 16.5, 9);
        segment(7.5, 12, 12.5, 12);
      case AppTab.songs:
        canvas.drawPath(
          Path()
            ..moveTo(9, 18)
            ..lineTo(9, 5)
            ..lineTo(20, 3)
            ..lineTo(20, 16),
          line,
        );
        ring(6, 18, 3);
        ring(17, 16, 3);
      case AppTab.takes:
        ring(12, 12, 9);
        dot(12, 12, 3.5);
    }
  }

  @override
  bool shouldRepaint(_TabIconPainter oldDelegate) =>
      tab != oldDelegate.tab || color != oldDelegate.color;
}
