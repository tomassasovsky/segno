import 'package:companion_ui/companion_ui.dart';
import 'package:companion_ui/src/widgets/slider_block.dart';
import 'package:companion_ui/src/widgets/slider_motion.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';

void main() {
  group('A SliderBlock that stands', () {
    const size = Size(100, 200);

    /// What it is drawn of at [value], with a line at .8.
    Future<_Drawn> drawAt(WidgetTester tester, double value) async {
      await tester.pumpLook(
        Center(
          child: SizedBox.fromSize(
            size: size,
            child: SliderLife(
              value: value,
              held: false,
              builder: (context, motion) => SliderBlock(
                motion: motion,
                axis: Axis.vertical,
                color: const Color(0xFFFF6B4A),
                markAt: .8,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final paint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byType(SliderBlock),
          matching: find.byType(CustomPaint),
        ),
      );
      final canvas = _Drawn();
      paint.painter!.paint(canvas, size);
      return canvas;
    }

    testWidgets('has its edge as high as the value, all across it', (
      tester,
    ) async {
      final edge = (await drawAt(tester, .25)).rects.last.rect;

      expect(edge.center.dy, closeTo(150, .01));
      expect(edge.left, closeTo(0, .01));
      expect(edge.width, closeTo(100, .01));
      expect(edge.height, lessThan(10));
    });

    testWidgets('has a line at its mark, which shows on the fill too', (
      tester,
    ) async {
      ({Rect rect, Color color}) mark(_Drawn drawn) => drawn.rects.singleWhere(
        (drawn) =>
            drawn.rect.height < 10 && (drawn.rect.center.dy - 40).abs() < .01,
      );
      final over = mark(await drawAt(tester, .25));
      expect(over.rect.width, closeTo(100, .01));

      // Under the level it lies on the colour, and is another one.
      final under = mark(await drawAt(tester, .95));
      expect(under.color, isNot(over.color));
    });
  });
}

/// Notes the rectangles where they are on the screen.
class _Drawn implements Canvas {
  final List<({Rect rect, Color color})> rects = [];
  final List<Matrix4> _saved = [];
  Matrix4 _way = Matrix4.identity();

  @override
  void save() => _saved.add(_way.clone());

  @override
  void restore() => _way = _saved.removeLast();

  @override
  void translate(double dx, double dy) => _way.translateByDouble(dx, dy, 0, 1);

  @override
  void rotate(double radians) => _way.rotateZ(radians);

  @override
  void scale(double sx, [double? sy]) => _way.scaleByDouble(sx, sy ?? sx, 1, 1);

  @override
  void drawRect(Rect rect, Paint paint) => rects.add((
    rect: MatrixUtils.transformRect(_way, rect),
    color: paint.color,
  ));

  @override
  void noSuchMethod(Invocation invocation) {}
}
