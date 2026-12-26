import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:flutter/widgets.dart';

/// Where something could be and nothing is yet, such as an empty track.
class DashedBox extends StatelessWidget {
  /// Creates a [DashedBox].
  const new({required this.radius, required this.child, super.key});

  /// Its corner.
  final double radius;

  /// What is in it.
  final Widget child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _DashedPainter(color: context.colors.rail, radius: radius),
    child: child,
  );
}

class const _DashedPainter({
  required final Color color,
  required final double radius,
}) extends CustomPainter {
  static const double _width = 1.5;
  static const double _dash = 4.5;
  static const double _gap = 3;

  @override
  void paint(Canvas canvas, Size size) {
    final outline = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(_width / 2),
          Radius.circular(radius),
        ),
      );
    final dashes = Path();
    for (final metric in outline.computeMetrics()) {
      for (var at = 0.0; at < metric.length; at += _dash + _gap) {
        dashes.addPath(metric.extractPath(at, at + _dash), Offset.zero);
      }
    }
    canvas.drawPath(
      dashes,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = _width,
    );
  }

  @override
  bool shouldRepaint(_DashedPainter oldDelegate) =>
      color != oldDelegate.color || radius != oldDelegate.radius;
}
