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
  });
}
