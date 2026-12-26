import 'package:companion/app/view/app_tab.dart';
import 'package:companion/app/view/app_tabs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';

void main() {
  for (final (bar, size, build) in [
    (
      TopTabs,
      const Size(860, 834),
      (ValueChanged<AppTab> onOpen) =>
          TopTabs(current: AppTab.beat, onOpen: onOpen),
    ),
    (
      BottomTabs,
      const Size(360, 780),
      (ValueChanged<AppTab> onOpen) =>
          BottomTabs(current: AppTab.beat, onOpen: onOpen),
    ),
  ]) {
    group(bar, () {
      testWidgets('tells a screen reader which tab is open', (tester) async {
        tester.useScreen(size);
        await tester.pumpApp(
          Align(alignment: Alignment.topCenter, child: build((_) {})),
        );

        expect(
          tester.getSemantics(find.text('Beat')),
          isSemantics(
            label: 'Beat',
            isButton: true,
            isSelected: true,
            hasTapAction: true,
          ),
        );
        expect(
          tester.getSemantics(find.text('Words')),
          isSemantics(label: 'Words', isButton: true, isSelected: false),
        );
        expect(find.bySemanticsLabel('Pages'), findsOneWidget);
      });

      testWidgets('reports the tab that was tapped', (tester) async {
        tester.useScreen(size);
        final opened = <AppTab>[];
        await tester.pumpApp(
          Align(alignment: Alignment.topCenter, child: build(opened.add)),
        );

        await tester.tap(find.text('Takes'));
        await tester.tap(find.text('Beat'));

        expect(opened, [AppTab.takes, AppTab.beat]);
      });

      testWidgets('fits its Spanish labels at twice the text size, in targets '
          'of 44 or more', (tester) async {
        tester.useScreen(size);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpApp(
          Align(alignment: Alignment.topCenter, child: build((_) {})),
          locale: const Locale('es'),
        );

        // An overflow fails the test by itself.
        expect(find.text('Canciones'), findsOneWidget);
        for (final tab in tester.renderObjectList<RenderBox>(
          find.byType(InkWell),
        )) {
          expect(tab.size.shortestSide, greaterThanOrEqualTo(44));
        }
      });
    });
  }
}
