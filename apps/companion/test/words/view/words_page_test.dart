import 'dart:async';

import 'package:companion/playing/playing.dart';
import 'package:companion/words/view/part_bar.dart';
import 'package:companion/words/view/words_buttons.dart';
import 'package:companion/words/view/words_cue.dart';
import 'package:companion/words/view/words_lines.dart';
import 'package:companion/words/words.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:songs_repository/songs_repository.dart';

import '../../helpers/helpers.dart';
import '../../playing/playing_songs.dart';
import '../words_songs.dart';

class _MockGoRouter extends Mock implements GoRouter;

const Size _tablet = Size(1194, 834);
const Size _phone = Size(440, 956);

void main() {
  group(WordsPage, () {
    // The harness's own face is twice as wide, and nothing would fit.
    setUpAll(loadScreenshotFonts);

    late WordsConsole console;
    late _MockGoRouter router;

    setUp(() {
      console = WordsConsole();
      router = _MockGoRouter();
    });

    Future<void> pumpWords(
      WidgetTester tester, {
      Size size = _tablet,
      SongBook book = lanternsBook,
      int part = 0,
      Locale? locale,
      bool isHidden = false,
    }) async {
      tester.useScreen(size);
      final songs = await songsWith(
        book: book,
        place: PlayingPlace(songId: 'lanterns', part: part),
      );
      // The songs are kept a moment later.
      addTearDown(() => tester.pump(const Duration(seconds: 1)));
      await tester.pumpApp(
        InheritedGoRouter(
          goRouter: router,
          child: BlocProvider(
            create: (_) => PlayingCubit(console: console, songs: songs),
            child: TickerMode(enabled: !isHidden, child: const WordsPage()),
          ),
        ),
        locale: locale,
        repositories: TestRepositories(console: console, songs: songs),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    /// Goes [bars] further, and lets the page see it.
    Future<void> pass(WidgetTester tester, num bars) async {
      console
        ..pass(bars)
        ..clock.anchor(console.clock.loop);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> tap(WidgetTester tester, String text) async {
      await tester.tap(find.text(text));
      await tester.pump();
    }

    Finder inCue(String text) =>
        find.descendant(of: find.byType(WordsCue), matching: find.text(text));

    Color? colorOf(WidgetTester tester, String line) => DefaultTextStyle.of(
      tester.element(
        find.descendant(of: find.byType(WordsLines), matching: find.text(line)),
      ),
    ).style.color;

    for (final size in const [_tablet, _phone]) {
      final wide = size == _tablet ? 'tablet' : 'phone';

      testWidgets('follows the loops on a $wide, and stops', (tester) async {
        await pumpWords(tester, size: size);
        expect(inCue('Begins with'), findsOneWidget);
        expect(inCue('Guitar'), findsOneWidget);

        await tap(tester, 'Follow from the next bar');
        await pass(tester, 6.5);
        final colors = tester.element(find.byType(WordsLines)).colors;
        expect(colorOf(tester, 'every window catching fire'), colors.ink);
        expect(colorOf(tester, 'say you’ll stay until the rain'), colors.dim);
        expect(inCue('Chorus'), findsOneWidget);
        expect(inCue('6'), findsOneWidget);
        expect(inCue('+ Drums'), findsOneWidget);
        expect(inCue('− Shaker'), findsOneWidget);

        await tap(tester, 'Stop words');
        expect(inCue('Begins with'), findsOneWidget);
        expect(console.sent, isEmpty);
      });
    }

    testWidgets('starts the loops with the words', (tester) async {
      console.halt();
      await pumpWords(tester);
      await tap(tester, 'Start');

      expect(console.sent, const [Play()]);
    });

    testWidgets('says how to go on from a part that repeats', (tester) async {
      await pumpWords(tester);
      await tap(tester, 'Follow from the next bar');
      await pass(tester, 5);
      await tap(tester, 'Stay here');

      expect(inCue('Staying on'), findsOneWidget);
      expect(inCue('Verse'), findsOneWidget);
      expect(
        tester.getSemantics(find.text('Stay here')),
        isSemantics(isButton: true, isToggled: true),
      );
    });

    testWidgets('goes to the part that is tapped', (tester) async {
      await pumpWords(tester);
      await tester.tap(find.bySemanticsLabel('Go to Bridge'));
      await pass(tester, 1);

      expect(inCue('Outro').evaluate(), isEmpty);
      expect(inCue('Chorus'), findsOneWidget);
      expect(
        tester.getSemantics(find.bySemanticsLabel('Go to Bridge')),
        isSemantics(isButton: true, isSelected: true),
      );
    });

    testWidgets('names the next song in the last part, which has no next', (
      tester,
    ) async {
      await pumpWords(tester, part: 7);
      await tap(tester, 'Follow from the next bar');
      expect(inCue('Last part'), findsOneWidget);
      expect(inCue('Then Night Bus'), findsOneWidget);

      await tap(tester, 'Next part');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('This is the last part'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('works by hand without a console, with every line to read', (
      tester,
    ) async {
      console
        ..clock.loop = null
        ..state = const ConsoleState();
      await pumpWords(tester);
      expect(find.text('Segno is off'), findsOneWidget);

      await tap(tester, 'Next part');
      await tester.pump(const Duration(milliseconds: 300));
      final ink = tester.element(find.byType(WordsLines)).colors.ink;
      for (final line in lanterns.parts[1].lines) {
        expect(colorOf(tester, line), ink);
      }
      expect(find.text('Stop words'), findsNothing);
    });

    testWidgets('says that the words run on when the console is lost', (
      tester,
    ) async {
      await pumpWords(tester);
      await tap(tester, 'Follow from the next bar');
      console.link(ConsoleLinkStatus.lost);
      await tester.pump();
      await tester.pump();

      expect(find.text('Segno is off · Not following Segno'), findsOneWidget);
      await pass(tester, 5);
      expect(find.text('every window catching fire'), findsOneWidget);
    });

    testWidgets('leads to Songs while there is none', (tester) async {
      when(() => router.go(any())).thenReturn(null);
      await pumpWords(tester, book: const SongBook());
      expect(find.text('No songs yet'), findsOneWidget);
      await tap(tester, 'Go to Songs');

      verify(() => router.go('/songs')).called(1);
    });

    testWidgets('says nothing about tracks for a song without any', (
      tester,
    ) async {
      await pumpWords(
        tester,
        book: SongBook(
          songs: [
            lanterns.copyWith(
              parts: [
                for (final part in lanterns.parts)
                  part.copyWith(tracks: const {}),
              ],
            ),
          ],
        ),
      );
      await tap(tester, 'Follow from the next bar');
      await pass(tester, 5);

      expect(inCue('Chorus'), findsOneWidget);
      expect(find.textContaining('− '), findsNothing);
      expect(find.text('Same tracks'), findsNothing);
    });

    testWidgets('keeps the line that is sung in sight in a long part', (
      tester,
    ) async {
      final lines = [for (var line = 1; line <= 24; line++) 'line $line'];
      await pumpWords(
        tester,
        size: _phone,
        book: SongBook(
          songs: [
            Song(
              id: 'lanterns',
              name: 'Long',
              parts: [SongPart(name: 'All', bars: 24, words: lines.join('\n'))],
            ),
          ],
        ),
      );
      await tap(tester, 'Follow from the next bar');
      await pass(tester, 15.5);
      await tester.pump(const Duration(milliseconds: 300));

      final view = tester.getRect(find.byType(WordsLines));
      final sung = tester.getRect(find.text('line 16'));
      expect(sung.center.dy, closeTo(view.center.dy, 2));
    });

    testWidgets('makes the words larger', (tester) async {
      await pumpWords(tester, part: 1);
      final line = find.text('every window catching fire');
      final before = tester.getSize(line).width;
      await tester.tap(find.bySemanticsLabel('Bigger words'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(tester.getSize(line).width, greaterThan(before));
    });

    group('a page-turn pedal', () {
      int part(WidgetTester tester) => tester
          .element(find.byType(WordsLines))
          .read<WordsCubit>()
          .state
          .place
          .part;

      for (final key in [
        LogicalKeyboardKey.pageDown,
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.space,
      ]) {
        testWidgets('goes to the next part with ${key.keyLabel}', (
          tester,
        ) async {
          console.transport(loopBars: 0);
          await pumpWords(tester);
          await tester.sendKeyEvent(key);
          await tester.pump();

          expect(part(tester), 1);
        });
      }

      testWidgets('starts the words with Space', (tester) async {
        await pumpWords(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();

        expect(find.text('Stop words'), findsOneWidget);
      });

      testWidgets('does nothing under another tab or a dialog', (tester) async {
        console.transport(loopBars: 0);
        await pumpWords(tester, isHidden: true);
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        expect(part(tester), 0);

        await pumpWords(tester);
        unawaited(
          showCompanionDialog<void>(
            context: tester.element(find.byType(WordsLines)),
            builder: (_) => const SizedBox.shrink(),
          ),
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        expect(part(tester), 0);
      });

      testWidgets('leaves Space to the button that has the focus', (
        tester,
      ) async {
        console.transport(loopBars: 0);
        await pumpWords(tester);
        Focus.of(tester.element(find.text('A+'))).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();

        expect(part(tester), 0);
      });
    });

    for (final size in const [
      _tablet,
      Size(1024, 768),
      Size(390, 844),
      Size(844, 390),
    ]) {
      testWidgets('cuts no text at $size, also in Spanish and larger', (
        tester,
      ) async {
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        await pumpWords(tester, size: size, locale: const Locale('es'));
        await tap(tester, 'Seguir desde el próximo compás');
        await pass(tester, 5);

        expect(
          clippedTexts(tester, within: find.byType(WordsButtons)),
          isEmpty,
        );
        if (size.height > 400) {
          expect(clippedTexts(tester, within: find.byType(WordsCue)), isEmpty);
        }
        for (final button in tester.renderObjectList<RenderBox>(
          find.descendant(
            of: find.byType(WordsButtons),
            matching: find.byType(InkWell),
          ),
        )) {
          expect(button.size.shortestSide, greaterThanOrEqualTo(44));
        }
      });
    }

    testWidgets('fills the line of the part as it is sung', (tester) async {
      await pumpWords(tester);
      await tap(tester, 'Follow from the next bar');
      await pass(tester, 1);
      double intro() => tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((paint) => paint.painter)
          .whereType<PartLinePainter>()
          .first
          .progress
          .value;
      expect(intro(), .25);
      console.pass(.5);
      await tester.pump();
      expect(intro(), .375);
    });
  });
}
