import 'package:companion/app/view/app_shell.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';

void main() {
  group(AppShell, () {
    for (final (bar, size) in const [
      (CompanionTopTabs, Size(860, 834)),
      (CompanionBottomTabs, Size(360, 780)),
    ]) {
      testWidgets('tells a screen reader which of the $bar is open', (
        tester,
      ) async {
        tester.useScreen(size);
        await tester.pumpWholeApp();
        await tester.tap(find.text('Beat'));
        await tester.pumpAndSettle();

        Finder tab(String label) =>
            find.descendant(of: find.byType(bar), matching: find.text(label));
        expect(
          tester.getSemantics(tab('Beat')),
          isSemantics(label: 'Beat', isButton: true, isSelected: true),
        );
        expect(
          tester.getSemantics(tab('Words')),
          isSemantics(label: 'Words', isButton: true, isSelected: false),
        );
        expect(find.bySemanticsLabel('Pages'), findsOneWidget);
        // The tab is kept a moment later.
        await tester.pump(const Duration(seconds: 1));
      });

      testWidgets('fits the Spanish labels of $bar at twice the text size, in '
          'targets of 44 or more', (tester) async {
        tester.useScreen(size);
        tester.platformDispatcher
          ..textScaleFactorTestValue = 2
          ..localesTestValue = const [Locale('es')];
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        await tester.pumpWholeApp();

        // An overflow fails the test by itself.
        expect(find.text('Canciones'), findsOneWidget);
        for (final tab in tester.renderObjectList<RenderBox>(
          find.descendant(of: find.byType(bar), matching: find.byType(InkWell)),
        )) {
          expect(tab.size.shortestSide, greaterThanOrEqualTo(44));
        }
      });
    }
  });
}
