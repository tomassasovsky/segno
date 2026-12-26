import 'package:companion/common/small_pedals.dart';
import 'package:companion/edit/edit.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion/sounds/sounds.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/helpers.dart';
import 'tryout.dart';

void main() {
  group('Without a console', () {
    late Tryout app;

    setUp(() => app = Tryout());

    testWidgets('the pedals of a track on Mix open its board on Sounds, each '
        'time', (tester) async {
      tester.useScreen(const Size(1194, 834));
      await app.open(tester);
      expect(find.byType(MixPage), findsOneWidget);

      for (final track in [3, 1]) {
        await tester.tap(
          find
              .descendant(
                of: find.byType(MixPage),
                matching: find.byType(SmallPedals),
              )
              .at(track),
          warnIfMissed: false,
        );
        await app.go(tester);
        expect(find.byType(SoundsPage), findsOneWidget);
        final name = app.repositories.console
            .value<TrackInfo>(StateKeys.track(track))!
            .name;
        // The heading, and the tile that is chosen.
        expect(
          find.descendant(
            of: find.byType(SoundsPage),
            matching: find.text(name),
          ),
          findsNWidgets(2),
          reason: name,
        );
        // The tabs are above the pedals, which have a knob of that name.
        await tester.tap(find.text(Tryout.l10n.tabMix).first);
        await app.go(tester);
      }
      await app.close(tester);
    });

    testWidgets('the first song that is made has its words to start', (
      tester,
    ) async {
      tester.useScreen(const Size(1194, 834));
      await app.open(tester);
      await tester.tap(find.text(Tryout.l10n.tabWords));
      await app.go(tester);
      await tester.tap(find.text(Tryout.l10n.wordsToSongs));
      await app.go(tester);

      await tester.tap(find.text(Tryout.l10n.songsNew));
      await app.go(tester);
      await tester.tap(find.text(Tryout.l10n.songsMake));
      await app.go(tester);
      await tester.tap(find.text(Tryout.l10n.tabWords));
      await app.go(tester);
      // The loops play already.
      await tester.tap(find.text(Tryout.l10n.wordsFollow));
      await app.go(tester);
      expect(find.text(Tryout.l10n.wordsFollow), findsNothing);
      expect(find.text(Tryout.l10n.wordsStop), findsOneWidget);
      await app.close(tester);
    });

    testWidgets('a take can be downloaded and then edited', (tester) async {
      tester.useScreen(const Size(1194, 834));
      await app.open(tester);
      await tester.tap(find.text(Tryout.l10n.tabTakes));
      await app.go(tester);

      final edit = find.widgetWithText(CompanionButton, Tryout.l10n.takesEdit);
      await tester.tap(edit);
      // Its size comes first.
      await app.waitFor(tester, find.textContaining(' MB'));
      await app.go(tester);
      await tester.tap(
        find.widgetWithText(CompanionButton, Tryout.l10n.takesDownload).last,
      );
      await app.waitFor(tester, find.byType(EditPage));
      await app.go(tester);
      expect(find.text(Tryout.l10n.takesDownloadTitle), findsNothing);
      await app.waitFor(tester, find.text(Tryout.l10n.editTrackLoop));

      // Edit covers the tabs, and what gives their text its style.
      final line = tester.renderObject<RenderParagraph>(
        find.text(Tryout.l10n.connectNotReal).last,
      );
      expect(line.text.style!.decoration, TextDecoration.none);

      await tester.tap(find.bySemanticsLabel(Tryout.l10n.takesBack));
      await app.go(tester);
      expect(find.byType(EditPage), findsNothing);
      expect(edit, findsOneWidget);
      await app.close(tester);
    });
  });
}
