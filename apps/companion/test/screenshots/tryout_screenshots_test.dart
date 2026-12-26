@Tags(['screenshots'])
library;

import 'package:companion/app/app.dart';
import 'package:companion/edit/edit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_art/pedal_art.dart';

import '../app/tryout.dart';
import '../helpers/helpers.dart';

/// Each page as whoever tries a new app without a console finds it.
void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
  });

  for (final size in const [Size(1194, 834), Size(1500, 960), Size(390, 844)]) {
    testWidgets('the app without a console at ${size.width}', (tester) async {
      tester.useScreen(size);
      await tester.runAsync(
        () => FxStompTextures.instance.load(
          onError: (asset, error) => throw StateError('$asset: $error'),
        ),
      );
      final app = Tryout();
      final l10n = Tryout.l10n;
      Future<void> show(String name) => expectLater(
        find.byType(App),
        matchesGoldenFile(
          'goldens/tryout-$name-${size.width.toInt()}x${size.height.toInt()}.png',
        ),
      );

      await app.open(tester);
      for (final (name, tab) in [
        ('mix', l10n.tabMix),
        ('sounds', l10n.tabSounds),
        ('beat', l10n.tabBeat),
        ('words', l10n.tabWords),
        ('songs', l10n.tabSongs),
        ('takes', l10n.tabTakes),
      ]) {
        await tester.tap(find.text(tab).last);
        await app.go(tester, 60);
        await show(name);
        if (name == 'songs') {
          await tester.tap(find.text(l10n.songsNew));
          await app.go(tester);
          await tester.tap(find.text(l10n.songsMake));
          await app.go(tester, 60);
          await show('song');
          await tester.tap(find.text(l10n.tabWords).last);
          await app.go(tester, 60);
          await show('words-song');
        }
      }

      if (size.width < kWideWidth) {
        await tester.tap(find.text(app.newestTake));
        await app.go(tester);
        await show('take');
      }
      final edit = find.widgetWithText(CompanionButton, l10n.takesEdit);
      await tester.tap(edit);
      await app.waitFor(tester, find.textContaining(' MB'));
      await app.go(tester);
      await show('take-download');
      await tester.tap(
        find.widgetWithText(CompanionButton, l10n.takesDownload).last,
      );
      await app.waitFor(tester, find.byType(EditPage));
      await app.go(tester);
      await tester.tap(find.bySemanticsLabel(l10n.takesBack));
      await app.go(tester);
      // The tracks in their colours.
      await app.waitFor(
        tester,
        find.byWidgetPredicate(
          (widget) => widget is StackedWave && widget.cuts.isNotEmpty,
        ),
      );
      await app.go(tester);
      await show('take-here');
      await tester.tap(edit);
      await app.go(tester);
      // Its pictures come one after the other.
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await app.go(tester, 1);
      }
      await show('edit');
      await app.close(tester);
    }, skip: !rendersScreenshots);
  }
}
