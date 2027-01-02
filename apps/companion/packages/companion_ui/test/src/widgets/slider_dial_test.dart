import 'dart:math' as math;

import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';

void main() {
  group(SliderDial, () {
    const color = Color(0xFF2BADFF);
    const size = Size.square(120);

    Future<_Drawn> drawAt(WidgetTester tester, double value) async {
      await tester.pumpLook(
        Center(
          child: SizedBox.fromSize(
            size: size,
            child: SliderLife(
              value: value,
              held: false,
              builder: (context, motion) =>
                  SliderDial(motion: motion, color: color, thickness: 12),
            ),
          ),
        ),
      );
      final paint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byType(SliderDial),
          matching: find.byType(CustomPaint),
        ),
      );
      final canvas = _Drawn(color);
      paint.painter!.paint(canvas, size);
      return canvas;
    }

    // From half past seven, clockwise, to half past four.
    for (final (value, sweep, edge) in [
      (0.0, 0.0, 135.0),
      (.5, 135.0, 270.0),
      (1.0, 270.0, 405.0),
    ]) {
      testWidgets('fills $sweep degrees at $value, with the edge at its end', (
        tester,
      ) async {
        final drawn = await drawAt(tester, value);

        expect(drawn.from, closeTo(135, .01));
        expect(drawn.sweep, closeTo(sweep, .01));
        // At both ends the edge is inside the ring, by half of its width.
        expect(drawn.edge, closeTo(edge, 3));
        expect(drawn.edge, inInclusiveRange(135, 405));
      });
    }
  });
}

/// What a dial draws, in degrees clockwise from three o'clock.
class _Drawn implements Canvas {
  new(this._color);

  final Color _color;
  final Matrix4 _way = Matrix4.identity();
  Offset _middle = Offset.zero;

  /// Where the fill begins, and how far it goes.
  double from = -1;
  double sweep = -1;

  /// Where the middle of the white edge is.
  double edge = -1;

  /// The place of [point], from the first quarter of the ring on.
  double _angleOf(Offset point) {
    final at = MatrixUtils.transformPoint(_way, point) - _middle;
    final angle = at.direction * 180 / math.pi;
    return angle < 90 ? angle + 360 : angle;
  }

  @override
  void translate(double dx, double dy) {
    _middle += Offset(dx, dy);
    _way.translateByDouble(dx, dy, 0, 1);
  }

  @override
  void rotate(double radians) => _way.rotateZ(radians);

  @override
  void scale(double sx, [double? sy]) => _way.scaleByDouble(sx, sy ?? sx, 1, 1);

  @override
  void drawArc(
    Rect rect,
    double startAngle,
    double sweepAngle,
    bool useCenter,
    Paint paint,
  ) {
    if (paint.shader != null ||
        paint.color.withValues(alpha: 1).toARGB32() != _color.toARGB32()) {
      return;
    }
    from = _angleOf(
      rect.center + Offset.fromDirection(startAngle, rect.width / 2),
    );
    sweep = sweepAngle * 180 / math.pi;
  }

  @override
  void drawRect(Rect rect, Paint paint) => edge = _angleOf(rect.center);

  @override
  void noSuchMethod(Invocation invocation) {}
}
