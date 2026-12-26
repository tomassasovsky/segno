@Tags(['screenshots'])
library;

import 'package:companion/app/app.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/helpers.dart';

void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
  });

  for (final size in const [
    Size(1194, 834),
    Size(1500, 960),
    Size(1280, 800),
    Size(1024, 768),
    Size(768, 1024),
    Size(440, 956),
    Size(390, 844),
  ]) {
    final name = '${size.width.toInt()}x${size.height.toInt()}';

    testWidgets('tabs at $name', (tester) async {
      tester.useScreen(size);
      await tester.pumpWholeApp();
      await expectLater(
        find.byType(App),
        matchesGoldenFile('goldens/tabs-$name.png'),
      );
    }, skip: !rendersScreenshots);
  }

  testWidgets('tabs in Spanish on a small phone', (tester) async {
    tester.useScreen(const Size(360, 780));
    tester.platformDispatcher.localesTestValue = const [Locale('es')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWholeApp();
    await tester.tap(find.text('Canciones'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(App),
      matchesGoldenFile('goldens/tabs-360x780-es.png'),
    );
    // The tab is kept a moment later.
    await tester.pump(const Duration(seconds: 1));
  }, skip: !rendersScreenshots);
}
