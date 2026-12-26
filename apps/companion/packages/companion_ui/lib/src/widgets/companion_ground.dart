import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// The ground every page lies on: lightest just above the middle, darkest at
/// the edges.
class CompanionGround extends StatelessWidget {
  /// Creates a [CompanionGround].
  const new({required this.child, super.key});

  /// What is in it.
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: const _GroundPainter(), child: child);
}

class const _GroundPainter() extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    // One round gradient, stretched to the page's shape.
    final radii = Size(size.width * .66, size.height * .74);
    final center = Offset(size.width * .5, size.height * .46);
    canvas
      ..save()
      ..clipRect(Offset.zero & size)
      ..translate(center.dx, center.dy)
      ..scale(radii.width, radii.height)
      ..drawRect(
        const Rect.fromLTRB(-1, -1, 1, 1),
        Paint()
          ..shader = ui.Gradient.radial(
            Offset.zero,
            1,
            const [Color(0xFF1D1D24), Color(0xFF111116), Color(0xFF0A0A0C)],
            const [0, .55, 1],
          ),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_GroundPainter oldDelegate) => false;
}
