import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/edge_fade_mask.dart';
import 'package:segno/theme/theme.dart';

void main() {
  group(EdgeFadeMask, () {
    Future<void> pump(WidgetTester tester, {double end = 0}) =>
        tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.neon,
            home: EdgeFadeMask(
              start: 0,
              end: end,
              axis: Axis.vertical,
              reach: 40,
              child: ListView(children: const [SizedBox(height: 4000)]),
            ),
          ),
        );

    testWidgets('masks only while something fades, and keeps the scroll', (
      tester,
    ) async {
      await pump(tester);
      expect(tester.layers.whereType<ShaderMaskLayer>(), isEmpty);
      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();
      final list = tester.state<ScrollableState>(find.byType(Scrollable));
      final scrolled = list.position.pixels;
      expect(scrolled, greaterThan(0));

      await pump(tester, end: 1);
      expect(tester.layers.whereType<ShaderMaskLayer>(), hasLength(1));
      await pump(tester);
      expect(tester.layers.whereType<ShaderMaskLayer>(), isEmpty);
      final after = tester.state<ScrollableState>(find.byType(Scrollable));
      expect(after, same(list));
      expect(after.position.pixels, scrolled);
    });

    testWidgets('paints what is behind over the ends instead, looking the '
        'same without a mask', (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(200, 60);
      addTearDown(tester.view.reset);
      // Behind: brighter to the bottom, as the Sound page's floor varies.
      Color behind(Offset place) =>
          Color.fromARGB(255, 10 + place.dy.round(), 10, 12);
      const picture = Key('picture');
      Future<ByteData> pixels({required bool paints}) async {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: RepaintBoundary(
              key: picture,
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xFF0A0A0C), Color(0xFF460A0C)],
                  ),
                ),
                child: Theme(
                  data: AppTheme.neon,
                  child: EdgeFadeMask(
                    start: 1,
                    end: 0.5,
                    axis: Axis.horizontal,
                    reach: 64,
                    behind: paints ? behind : null,
                    child: const Center(
                      child: SizedBox(
                        width: 200,
                        height: 30,
                        child: ColoredBox(color: Color(0xFFF3F4F7)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(
          tester.layers.whereType<ShaderMaskLayer>(),
          hasLength(paints ? 0 : 1),
        );
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(picture),
        );
        return (await tester.runAsync(() async {
          final image = await boundary.toImage();
          final bytes = await image.toByteData();
          image.dispose();
          return bytes!;
        }))!;
      }

      final masked = await pixels(paints: false);
      final painted = await pixels(paints: true);
      var most = 0;
      for (var i = 0; i < masked.lengthInBytes; i++) {
        most = math.max(most, (masked.getUint8(i) - painted.getUint8(i)).abs());
      }
      expect(most, lessThanOrEqualTo(3));
    });
  });
}
