@Tags(['screenshots'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/view/pedal_setup/touch_test_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

import '../helpers/helpers.dart';

/// THROWAWAY (test/pedals-touch-sizes): renders the touch test, and checks
/// that no part overlaps another at either size.
void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
  });

  for (final size in const [56, 64]) {
    testWidgets('$size px', (tester) async {
      for (final parts in [
        editorParts(size.toDouble()),
        dialogParts(size.toDouble()),
      ]) {
        for (final a in parts) {
          expect(a.y + a.h, lessThanOrEqualTo(1080), reason: a.name);
          for (final b in parts) {
            if (a == b) continue;
            final ra = Rect.fromLTWH(a.x, a.y, a.w, a.h);
            final rb = Rect.fromLTWH(b.x, b.y, b.w, b.h);
            expect(ra.overlaps(rb), isFalse, reason: '${a.name}, ${b.name}');
          }
        }
      }
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.neon,
          home: const TouchTestPage(),
        ),
      );
      await tester.tap(find.byKey(Key('touch_test_$size')));
      await tester.pumpAndSettle();

      Future<void> result(String text) async {
        await tester.pumpAndSettle();
        expect(find.text(text), findsOneWidget);
      }

      // A hit, a miss in the gap over Add control, and a hit after it.
      await tester.tap(find.byKey(const Key('touch_part_Pedal type')));
      await result('Last: Pedal type   ·   Hits: 1   ·   Misses: 0');
      await tester.tapAt(const Offset(1790, 738));
      await result('Last: missed   ·   Hits: 1   ·   Misses: 1');
      await tester.tap(find.byKey(const Key('touch_part_Add control')));
      await result('Last: Add control   ·   Hits: 2   ·   Misses: 1');
      if (rendersScreenshots) {
        await expectLater(
          find.byType(TouchTestPage),
          matchesGoldenFile('goldens/touch_test_editor_$size.png'),
        );
      }
      await tester.tap(find.byKey(const Key('touch_test_Dialog')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('touch_part_Remove')));
      await result('Last: Remove   ·   Hits: 1   ·   Misses: 0');
      if (rendersScreenshots) {
        await expectLater(
          find.byType(TouchTestPage),
          matchesGoldenFile('goldens/touch_test_dialog_$size.png'),
        );
      }
    });
  }
}
