import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/still_picture.dart';

void main() {
  group(StillPicture, () {
    late int drawn;

    setUp(() => drawn = 0);

    Future<void> pump(
      WidgetTester tester, {
      Offset at = Offset.zero,
      double scale = 1,
      double turn = 0,
      Color color = const Color(0xFF00FF00),
    }) => tester.pumpWidget(
      Align(
        alignment: Alignment.topLeft,
        child: Transform(
          transform: Matrix4.identity()
            ..translateByDouble(at.dx, at.dy, 0, 1)
            ..rotateZ(turn)
            ..scaleByDouble(scale, scale, 1, 1),
          child: StillPicture(
            child: CustomPaint(
              size: const Size(100, 50),
              painter: _Painter(color, () => drawn++),
            ),
          ),
        ),
      ),
    );

    RenderStillPicture picture(WidgetTester tester) =>
        tester.renderObject(find.byType(StillPicture));

    testWidgets('shows the picture it took, without drawing the child again', (
      tester,
    ) async {
      await pump(tester);
      expect(drawn, 1);
      expect(picture(tester).taken, 1);
      expect(picture(tester), paints..drawImageRect());
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(drawn, 2, reason: 'the matcher painted it once more');
    });

    testWidgets('takes it again when the child changes', (tester) async {
      await pump(tester);
      await pump(tester, color: const Color(0xFFFF0000));
      expect(picture(tester).taken, 2);
    });

    testWidgets('moves the picture along, and takes it again at rest', (
      tester,
    ) async {
      await pump(tester);
      for (var i = 1; i <= 5; i++) {
        await pump(tester, at: Offset(i * 3.3, 0), scale: 1 + i / 100);
      }
      expect(picture(tester).taken, 1);
      await tester.pumpAndSettle();
      expect(picture(tester).taken, 2);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('takes it again on the way once it has doubled', (
      tester,
    ) async {
      await pump(tester);
      await pump(tester, scale: 2.5);
      await pump(tester, scale: 2.6);
      expect(picture(tester).taken, 2);
    });

    testWidgets('draws the child itself while it is turned', (tester) async {
      await pump(tester, turn: 0.2);
      expect(picture(tester).taken, 0);
      expect(drawn, 1);
      await pump(tester);
      await tester.pumpAndSettle();
      expect(picture(tester).taken, 1);
    });
  });
}

class _Painter extends CustomPainter {
  const new(this.color, this.onPaint);

  final Color color;
  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) {
    onPaint();
    canvas.drawRect(Offset.zero & size, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_Painter oldDelegate) => oldDelegate.color != color;
}
