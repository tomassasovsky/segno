import 'dart:async';

import 'package:companion/app/app.dart';
import 'package:companion/beat/beat.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion/songs/songs.dart';
import 'package:companion/sounds/sounds.dart';
import 'package:companion/takes/takes.dart';
import 'package:companion/words/words.dart';
import 'package:companion_ui/companion_ui.dart';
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
      (tablet, CompanionTopTabs, CompanionBottomTabs),
      (phone, CompanionBottomTabs, CompanionTopTabs),
    ]) {
      testWidgets('opens on Mix, and every tab of $bar opens its page', (
        tester,
      ) async {
        tester.useScreen(size);
        await tester.pumpWholeApp();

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
      await tester.pumpWholeApp();
      await tester.tap(find.text('Songs'));
      await tester.pumpAndSettle();

      tester.view.physicalSize = phone;
      await tester.pumpAndSettle();

      expect(find.byType(CompanionBottomTabs), findsOneWidget);
      expect(find.byType(SongsPage), findsOneWidget);
    });

    testWidgets('shows a message over any page', (tester) async {
      await tester.pumpWholeApp();

      CompanionToasts.of(tester.element(find.byType(MixPage))).show('Hello');
      await tester.pump();

      expect(find.text('Hello'), findsOneWidget);
      // Its time runs out before the test ends.
      await tester.pumpAndSettle(const Duration(seconds: 3));
      expect(find.text('Hello'), findsNothing);
    });

    testWidgets('is larger on a large screen, in a dialog too', (tester) async {
      tester.useScreen(const Size(1600, 1000));
      await tester.pumpWholeApp();

      late CompanionScale scale;
      unawaited(
        showCompanionDialog<void>(
          context: tester.element(find.byType(MixPage)),
          builder: (context) {
            scale = context.scale;
            return const SizedBox();
          },
        ),
      );
      await tester.pump();

      expect(scale.factor, CompanionScale.forWidth(1600).factor);
      expect(scale.factor, greaterThan(1));
    });

    testWidgets("takes Material's own strings from the device's language", (
      tester,
    ) async {
      tester.platformDispatcher.localesTestValue = const [Locale('es')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      await tester.pumpWholeApp();

      final context = tester.element(find.byType(MixPage));
      expect(context.l10n.localeName, 'es');
      expect(MaterialLocalizations.of(context).cancelButtonLabel, 'Cancelar');
    });
  });
}
