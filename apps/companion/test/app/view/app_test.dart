import 'package:companion/app/app.dart';
import 'package:companion/app/view/app_tabs.dart';
import 'package:companion/beat/beat.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion/songs/songs.dart';
import 'package:companion/sounds/sounds.dart';
import 'package:companion/takes/takes.dart';
import 'package:companion/words/words.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';

void main() {
  group(App, () {
    const tablet = Size(1194, 834);
    const phone = Size(390, 844);
    const pages = {
      'Sounds': SoundsPage,
      'Beat': BeatPage,
      'Words': WordsPage,
      'Songs': SongsPage,
      'Takes': TakesPage,
      'Mix': MixPage,
    };

    for (final (size, bar, other) in [
      (tablet, TopTabs, BottomTabs),
      (phone, BottomTabs, TopTabs),
    ]) {
      testWidgets('opens on Mix, and every tab of $bar opens its page', (
        tester,
      ) async {
        tester.useScreen(size);
        await tester.pumpWidget(const App());
        await tester.pumpAndSettle();

        expect(find.byType(other), findsNothing);
        expect(find.byType(MixPage), findsOneWidget);

        for (final MapEntry(key: label, value: page) in pages.entries) {
          await tester.tap(
            find.descendant(of: find.byType(bar), matching: find.text(label)),
          );
          await tester.pumpAndSettle();
          expect(find.byType(page), findsOneWidget, reason: label);
        }
      });
    }

    testWidgets('keeps the open tab when the screen gets narrower', (
      tester,
    ) async {
      tester.useScreen(tablet);
      await tester.pumpWidget(const App());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Songs'));
      await tester.pumpAndSettle();

      tester.view.physicalSize = phone;
      await tester.pumpAndSettle();

      expect(find.byType(BottomTabs), findsOneWidget);
      expect(find.byType(SongsPage), findsOneWidget);
    });

    testWidgets("takes Material's own strings from the device's language", (
      tester,
    ) async {
      tester.platformDispatcher.localesTestValue = const [Locale('es')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      await tester.pumpWidget(const App());
      await tester.pumpAndSettle();

      final context = tester.element(find.byType(MixPage));
      expect(context.l10n.localeName, 'es');
      expect(MaterialLocalizations.of(context).cancelButtonLabel, 'Cancelar');
    });
  });
}
