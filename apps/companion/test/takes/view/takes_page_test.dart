import 'package:bloc_test/bloc_test.dart';
import 'package:companion/connect/connect.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/takes.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:takes_repository/takes_repository.dart';

import '../../helpers/helpers.dart';
import '../scripted_takes.dart';

class _MockLinkCubit extends MockCubit<LinkState> implements LinkCubit;

const _wide = Size(1194, 834);
const _phone = Size(390, 844);

final AppLocalizations _l10n = lookupAppLocalizations(const Locale('en'));

void main() {
  group(TakesPage, () {
    late TakesConsole console;
    late ScriptedTakes takes;

    setUp(() {
      console = TakesConsole([
        item('a', name: 'Paper Lanterns', at: DateTime.now()),
        item('b', name: 'Night Bus'),
      ]);
      takes = ScriptedTakes()..bytes = 92000000;
    });

    Future<void> pumpPage(
      WidgetTester tester, {
      Size size = _wide,
      bool isShown = true,
      Locale? locale,
    }) async {
      tester.useScreen(size);
      final link = _MockLinkCubit();
      when(() => link.state).thenReturn(const LinkState());
      await tester.pumpApp(
        locale: locale,
        repositories: TestRepositories(console: console, takes: takes),
        MultiBlocProvider(
          providers: [
            BlocProvider<LinkCubit>.value(value: link),
            BlocProvider(
              create: (_) => DownloadCubit(console: console, takes: takes),
            ),
          ],
          child: TickerMode(enabled: isShown, child: const TakesPage()),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    /// Ends the page, so that nothing waits for the picture any more.
    Future<void> close(WidgetTester tester) =>
        tester.pumpWidget(const SizedBox());

    Finder button(String label) =>
        find.widgetWithText(CompanionPlayButton, label);

    group('on a wide screen', () {
      testWidgets('shows the newest take beside the list, and another after a '
          'tap', (tester) async {
        await pumpPage(tester);
        expect(find.text('Paper Lanterns'), findsNWidgets(2));
        expect(find.text('Today, 2 min'), findsNWidgets(2));

        await tester.tap(find.text('Night Bus'));
        await tester.pump();
        expect(find.text('Night Bus'), findsNWidgets(2));
        await close(tester);
      });

      testWidgets('says of the open take that it was deleted', (tester) async {
        await pumpPage(tester);
        await tester.tap(find.text('Night Bus'));
        await tester.pump();
        console.list([item('a')]);
        await tester.pump();
        await tester.pump();
        expect(find.text(_l10n.takesGone), findsOneWidget);
        expect(button('Listen'), findsNothing);
        await close(tester);
      });
    });

    group('the take that plays', () {
      setUp(() => takes.keep([localTake('a')]));

      testWidgets('goes on when a newer one comes', (tester) async {
        await pumpPage(tester);
        await tester.tap(button('Listen'));
        await tester.pump();
        console.list([item('new'), item('a', name: 'Paper Lanterns')]);
        await tester.pump();
        await tester.pump();

        expect(button('Stop'), findsOneWidget);
        expect(find.text('Paper Lanterns'), findsNWidgets(2));
        expect(takes.calls, isNot(contains('pause')));
        await close(tester);
      });

      testWidgets('goes on when the screen is turned', (tester) async {
        await pumpPage(tester);
        await tester.tap(button('Listen'));
        await tester.pump();

        for (final size in [_phone, _wide]) {
          tester.useScreen(size);
          await tester.pump();
          await tester.pump();
          expect(button('Stop'), findsOneWidget);
        }
        expect(takes.calls, isNot(contains('pause')));
        await close(tester);
      });
    });

    group('on a phone', () {
      testWidgets('shows the list, then the take, and goes back with the '
          'button and with the system', (tester) async {
        await pumpPage(tester, size: _phone);
        expect(button('Listen'), findsNothing);

        for (final back in [
          () => tester.tap(find.bySemanticsLabel('Back to takes')),
          () => tester.binding.handlePopRoute(),
        ]) {
          await tester.tap(find.text('Paper Lanterns'));
          await tester.pump();
          expect(button('Listen'), findsOneWidget);
          expect(find.text('Night Bus'), findsNothing);
          await back();
          await tester.pump();
          expect(find.text('Night Bus'), findsOneWidget);
        }
        await close(tester);
      });

      testWidgets('going back stops the sound', (tester) async {
        takes.keep([localTake('a')]);
        await pumpPage(tester, size: _phone);
        await tester.tap(find.text('Paper Lanterns'));
        await tester.pump();
        await tester.tap(button('Listen'));
        await tester.pump();
        expect(button('Stop'), findsOneWidget);

        await tester.tap(find.bySemanticsLabel('Back to takes'));
        await tester.pump();
        expect(takes.calls.last, 'pause');
        await close(tester);
      });
    });

    testWidgets('stops the sound when another tab shows', (tester) async {
      takes.keep([localTake('a')]);
      await pumpPage(tester);
      await tester.tap(button('Listen'));
      await tester.pump();
      expect(button('Stop'), findsOneWidget);

      await pumpPage(tester, isShown: false);
      expect(takes.calls.last, 'pause');
      expect(button('Listen'), findsOneWidget);
      await close(tester);
    });

    testWidgets('keeps a star, and shows only those with one', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpPage(tester);
      await tester.tap(find.bySemanticsLabel('Keep Night Bus'));
      expect(takes.calls.last, 'setKept b true');

      await tester.tap(find.text('Kept'));
      await tester.pump();
      expect(find.text(_l10n.takesNoneKept), findsOneWidget);

      takes.keep([localTake('b', files: null, kept: true)]);
      await tester.pump();
      await tester.pump();
      expect(find.text('Night Bus'), findsOneWidget);
      expect(find.text(_l10n.takesStarsHere), findsOneWidget);
      semantics.dispose();
      await close(tester);
    });

    testWidgets('tells in the list how each take is', (tester) async {
      console.list([
        for (final id in ['a', 'b', 'c']) item(id),
      ]);
      takes
        ..keep([
          localTake('b'),
          localTake(
            'c',
            files: null,
            balance: const TakeBalance(tracks: {0: .5}),
          ),
        ])
        ..come(comingTake('a'));
      await pumpPage(tester, size: _phone);
      expect(find.text('2 min · Downloading'), findsOneWidget);
      expect(find.text('2 min · Downloaded'), findsOneWidget);
      expect(find.text('2 min · Balance fixed'), findsOneWidget);
      await close(tester);
    });

    group('without takes', () {
      testWidgets('says so when the console has none', (tester) async {
        console.list([]);
        await pumpPage(tester);
        expect(find.text(_l10n.takesNone), findsOneWidget);
      });

      testWidgets('asks for the console when it is off', (tester) async {
        console = TakesConsole()..link(ConsoleLinkStatus.lost);
        await pumpPage(tester);
        expect(find.text(_l10n.takesOff), findsOneWidget);
      });

      testWidgets('says nothing while it may still tell', (tester) async {
        console = TakesConsole();
        await pumpPage(tester);
        expect(find.text(_l10n.takesOff), findsNothing);
        expect(find.text(_l10n.takesNone), findsNothing);
      });
    });

    group('the open take', () {
      testWidgets('says how much comes first, and then how far it is', (
        tester,
      ) async {
        await pumpPage(tester);
        expect(
          find.text('Listening first brings 92 MB to this device'),
          findsOneWidget,
        );
        await tester.tap(button('Listen'));
        expect(takes.calls.last, 'get a mix Paper Lanterns');

        takes.come(comingTake('a'));
        await tester.pump();
        await tester.pump();
        expect(find.text('12 MB of 92 MB'), findsOneWidget);
        expect(button('Stop'), findsOneWidget);
        await close(tester);
      });

      for (final (halt, words) in [
        (DownloadHalt.recording, 'Waits while Segno records'),
        (DownloadHalt.console, 'Waiting for Segno to be switched on'),
        (
          DownloadHalt.space,
          'This take needs 92 MB and did not fit on this device',
        ),
        (DownloadHalt.gone, 'Segno does not have this take any more.'),
      ]) {
        testWidgets('says why nothing comes: ${halt.name}', (tester) async {
          takes.come(comingTake('a', halt: halt));
          await pumpPage(tester);
          expect(find.text(words), findsOneWidget);
          await close(tester);
        });
      }

      testWidgets('gets every track, and is not asked for them twice', (
        tester,
      ) async {
        takes.keep([localTake('a')]);
        await pumpPage(tester);
        expect(find.text(_l10n.takesDownloadText), findsOneWidget);
        await tester.tap(find.text('Download'));
        expect(takes.calls.last, 'get a everyTrack Paper Lanterns');

        takes.come(comingTake('a', files: TakeFiles.everyTrack));
        await tester.pump();
        await tester.pump();
        expect(find.text(_l10n.takesDownloadText), findsNothing);
        expect(
          tester
              .widget<CompanionButton>(
                find.widgetWithText(CompanionButton, 'Download'),
              )
              .onPressed,
          isNull,
        );
        await close(tester);
      });

      testWidgets('has no tracks to get while they are made or without the '
          'console', (tester) async {
        bool canGet() =>
            tester
                .widget<CompanionButton>(
                  find.widgetWithText(CompanionButton, 'Download'),
                )
                .onPressed !=
            null;

        await pumpPage(tester);
        expect(canGet(), isTrue);
        console.list([item('a', stems: StemsStatus.coming)]);
        await tester.pump();
        await tester.pump();
        expect(canGet(), isFalse);
        console
          ..list([item('a')])
          ..link(ConsoleLinkStatus.lost);
        await tester.pump();
        await tester.pump();
        expect(canGet(), isFalse);
        await close(tester);
      });

      testWidgets('says that its tracks are still being made ready', (
        tester,
      ) async {
        console.list([item('a', stems: StemsStatus.coming)]);
        await pumpPage(tester);
        expect(find.text(_l10n.takesComing), findsOneWidget);
        expect(button('Listen'), findsOneWidget);
        await close(tester);
      });

      testWidgets('says that it is only on this device any more', (
        tester,
      ) async {
        console.list([]);
        takes.keep([localTake('a')]);
        await pumpPage(tester);
        expect(find.text(_l10n.takesOnlyHere), findsOneWidget);
        await close(tester);
      });

      testWidgets('says why there is no picture', (tester) async {
        console.transport();
        await pumpPage(tester);
        expect(find.text(_l10n.takesPicturePlaying), findsOneWidget);

        console.rig(takeArmed: true);
        await tester.pump();
        await tester.pump();
        expect(find.text(_l10n.takesPictureRecording), findsOneWidget);
        await close(tester);
      });

      testWidgets('cannot be heard without the console, unless it is here', (
        tester,
      ) async {
        console.link(ConsoleLinkStatus.lost);
        takes.keep([localTake('b')]);
        await pumpPage(tester);
        expect(find.text(_l10n.takesListenOff), findsOneWidget);
        expect(
          tester.widget<CompanionPlayButton>(button('Listen')).onPressed,
          isNull,
        );

        await tester.tap(find.text('Night Bus'));
        await tester.pump();
        expect(find.text(_l10n.takesListenOff), findsNothing);
        await tester.tap(button('Listen'));
        await tester.pump();
        expect(takes.calls.last, 'listen b 0');
        await close(tester);
      });

      testWidgets('says that this device cannot play it', (tester) async {
        takes
          ..keep([localTake('a')])
          ..unplayable = const TakePlayerException('/takes/a/master.wav');
        await pumpPage(tester);
        await tester.tap(button('Listen'));
        await tester.pump();
        await tester.pump();
        expect(find.text(_l10n.takesUnplayable), findsOneWidget);
        await close(tester);
      });
    });

    group('the waveform', () {
      setUp(
        () => takes
          ..picture = Uint8List(kPeakCount)
          ..keep([
            localTake(
              'a',
              trim: const TakeStretch(from: 48000 * 30, to: 48000 * 130),
            ),
          ]),
      );

      Finder wave() => find.byType(CompanionDrag);

      testWidgets('plays from where it is tapped, in the trim', (tester) async {
        await pumpPage(tester);
        final area = tester.getRect(wave());
        await tester.tapAt(area.center);
        await tester.pump();
        expect(takes.calls.last, 'listen a 35');

        // Before the trim is its start.
        await tester.tapAt(area.centerLeft + const Offset(20, 0));
        await tester.pump();
        expect(takes.calls.last, 'listen a 0');
        await close(tester);
      });

      testWidgets('plays from where a drag ends', (tester) async {
        await pumpPage(tester);
        final width = tester.getSize(wave()).width;
        final finger = await tester.startGesture(tester.getCenter(wave()));
        await finger.moveBy(const Offset(10, 0));
        await finger.moveBy(Offset(width / 4, 0));
        await tester.pump();
        expect(takes.calls, isNot(contains(startsWith('listen'))));
        await finger.up();
        await tester.pump();
        // A quarter of 130 s from the start of the trim, as the value goes on
        // from where it was, and the few pixels before that.
        expect(
          takes.calls.last,
          isIn(['listen a 32', 'listen a 33', 'listen a 34']),
        );
        await close(tester);
      });

      testWidgets('goes on with the keyboard and a screen reader', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await pumpPage(tester);
        final node = tester.getSemantics(wave());
        expect(node.label, 'Place in the take');
        expect(node.value, '0:00 of 1:40');
        tester.semantics.increase(find.semantics.byLabel('Place in the take'));
        await tester.pump();
        expect(takes.calls.last, 'listen a 6');
        semantics.dispose();
        await close(tester);
      });

      testWidgets('has the time under it, which follows the sound', (
        tester,
      ) async {
        await pumpPage(tester);
        await tester.tap(button('Listen'));
        await tester.pump();
        takes.hear(const Duration(seconds: 62));
        await tester.pump();
        await tester.pump();
        expect(find.text('1:02 of 1:40'), findsOneWidget);

        takes.hear(null);
        await tester.pump();
        await tester.pump();
        expect(find.text('0:00 of 1:40'), findsOneWidget);
        expect(button('Listen'), findsOneWidget);
        await close(tester);
      });
    });

    group('at a text size of 1.3', () {
      // The harness's own font is wider than any.
      setUpAll(loadScreenshotFonts);

      for (final locale in const [Locale('en'), Locale('es')]) {
        for (final size in const [_wide, _phone]) {
          testWidgets('clips nothing in ${locale.languageCode} at '
              '${size.width.toInt()}', (tester) async {
            tester.platformDispatcher.textScaleFactorTestValue = 1.3;
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            console.list([
              item('a', at: DateTime(2025, 9, 21), stems: StemsStatus.coming),
            ]);
            takes.come(comingTake('a', halt: DownloadHalt.space));
            await pumpPage(tester, size: size, locale: locale);
            expect(clippedTexts(tester), isEmpty);
            if (size == _phone) {
              await tester.tap(find.text('Take a'));
              await tester.pump();
              await tester.pump();
              expect(clippedTexts(tester), isEmpty);
            }
            await close(tester);
          });
        }
      }
    });
  });
}
