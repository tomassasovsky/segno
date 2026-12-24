import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/page_picture_transition.dart';

/// Counts how often the page is painted.
class _Page extends CustomPainter {
  int painted = 0;

  @override
  void paint(Canvas canvas, Size size) {
    painted++;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFFF0000),
    );
  }

  @override
  bool shouldRepaint(_Page oldDelegate) => false;
}

void main() {
  group(PagePictureTransition, () {
    late _Page page;
    late AnimationController route;

    setUp(() => page = _Page());

    Future<void> pump(WidgetTester tester, {bool reduced = false}) async {
      route = AnimationController(
        vsync: tester,
        duration: const Duration(milliseconds: 100),
      );
      addTearDown(route.dispose);
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: PagePictureTransition(
              animation: route,
              curve: Curves.linear,
              child: CustomPaint(painter: page, size: Size.infinite),
            ),
          ),
        ),
      );
    }

    RenderObject shown(WidgetTester tester) =>
        tester.renderObject(find.byType(SnapshotWidget));

    testWidgets('draws the page once on its way in, then directly', (
      tester,
    ) async {
      await pump(tester);
      expect(page.painted, 0);
      route.forward().ignore();
      await tester.pump();
      for (var i = 0; i < 9; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(page.painted, 1);
      await tester.pumpAndSettle();
      expect(page.painted, 2);
      expect(shown(tester), paints..rect());
    });

    testWidgets('fades and grows the picture from 96%', (tester) async {
      await pump(tester);
      route.forward().ignore();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        shown(tester),
        paints
          ..save()
          ..transform(
            matrix4: equals(
              (Matrix4.translationValues(400, 300, 0)
                    ..scaleByDouble(0.98, 0.98, 1, 1)
                    ..translateByDouble(-400, -300, 0, 1))
                  .storage,
            ),
          )
          ..drawImageRect(
            destination: const Rect.fromLTWH(0, 0, 800, 600),
            color: const Color.fromRGBO(0, 0, 0, 0.5),
          )
          ..restore(),
      );
      await tester.pumpAndSettle();
    });

    testWidgets('grows a sheet from its corner as it comes down, with its '
        'shadow in the picture', (tester) async {
      const room = EdgeInsets.fromLTRB(10, 20, 30, 40);
      route = AnimationController(
        vsync: tester,
        duration: const Duration(milliseconds: 100),
      );
      addTearDown(route.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: PagePictureTransition(
              animation: route,
              curve: Curves.linear,
              scale: 0.88,
              towards: Alignment.topRight,
              drop: 24,
              room: room,
              child: CustomPaint(painter: page, size: const Size(200, 100)),
            ),
          ),
        ),
      );
      route.forward().ignore();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        shown(tester),
        paints
          ..transform(
            matrix4: equals(
              (Matrix4.translationValues(210, 20 - 12, 0)
                    ..scaleByDouble(0.94, 0.94, 1, 1)
                    ..translateByDouble(-210, -20, 0, 1))
                  .storage,
            ),
          )
          ..drawImageRect(destination: const Rect.fromLTWH(0, 0, 240, 160)),
      );
      await tester.pumpAndSettle();
    });

    testWidgets('only fades with reduced motion', (tester) async {
      await pump(tester, reduced: true);
      route.forward().ignore();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        shown(tester),
        paints
          ..transform(matrix4: equals(Matrix4.identity().storage))
          ..drawImageRect(color: const Color.fromRGBO(0, 0, 0, 0.5)),
      );
      await tester.pumpAndSettle();
    });

    testWidgets('leaves as a picture too', (tester) async {
      await pump(tester);
      route.value = 1;
      await tester.pump();
      final painted = page.painted;
      route.reverse().ignore();
      await tester.pump();
      for (var i = 0; i < 9; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(page.painted, painted + 1);
      await tester.pumpAndSettle();
      expect(shown(tester), paintsNothing);
    });
  });
}
