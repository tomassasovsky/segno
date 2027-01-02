@Tags(['screenshots'])
library;

import 'package:companion/app/app_tab.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion/words/words.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:songs_repository/songs_repository.dart';

import '../helpers/helpers.dart';
import '../playing/playing_songs.dart';
import '../words/words_songs.dart';

/// Words as in the drawing, without the tabs. Under them each picture leaves
/// the room they take.
void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
    WidgetsApp.debugAllowBannerOverride = false;
  });

  Future<void> render(
    WidgetTester tester,
    String name, {
    required Size size,
    WordsConsole? console,
    SongBook book = lanternsBook,
    int part = 0,
    Locale? locale,
    double textScale = 1,
    Future<void> Function(WordsConsole console)? act,
  }) async {
    tester
      ..useScreen(size)
      ..platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final here = console ?? WordsConsole();
    final songs = await songsWith(
      book: book,
      place: PlayingPlace(songId: 'lanterns', part: part),
    );
    final wide = size.width >= kWideWidth;
    await tester.pumpApp(
      BlocProvider(
        create: (_) => PlayingCubit(console: here, songs: songs),
        // The page's ground, which the plain harness covers.
        child: CompanionGround(
          child: Padding(
            padding: wide
                ? const EdgeInsets.only(top: 56)
                : const EdgeInsets.only(bottom: 70),
            child: const WordsPage(),
          ),
        ),
      ),
      locale: locale,
      repositories: TestRepositories(console: here, songs: songs),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await act?.call(here);
    here.clock.anchor(here.clock.loop);
    await tester.pump();
    // A line takes a moment to change its colour.
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 250));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(
        'goldens/${AppTab.words.name}-$name-${size.width.toInt()}x'
        '${size.height.toInt()}.png',
      ),
    );
  }

  /// Starts the words, and goes [bars] on.
  Future<void> Function(WordsConsole) sing(
    WidgetTester tester,
    num bars, {
    String start = 'Follow from the next bar',
  }) => (console) async {
    await tester.tap(find.text(start));
    await tester.pump();
    console.pass(bars);
  };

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

    testWidgets('sung at $name', (tester) async {
      await render(tester, 'on', size: size, act: sing(tester, 7.4));
    }, skip: !rendersScreenshots);

    testWidgets('not started at $name', (tester) async {
      await render(
        tester,
        'start',
        size: size,
        console: WordsConsole()..halt(),
      );
    }, skip: !rendersScreenshots);

    testWidgets('a bar before the next part at $name', (tester) async {
      await render(tester, 'soon', size: size, act: sing(tester, 11.7));
    }, skip: !rendersScreenshots);
  }

  for (final size in const [Size(1194, 834), Size(390, 844)]) {
    final name = '${size.width.toInt()}x${size.height.toInt()}';

    testWidgets('staying at $name', (tester) async {
      await render(
        tester,
        'stay',
        size: size,
        act: (console) async {
          await sing(tester, 7.4)(console);
          console.clock.anchor(console.clock.loop);
          await tester.pump();
          await tester.tap(find.text('Stay here'));
        },
      );
    }, skip: !rendersScreenshots);

    testWidgets('in the last part at $name', (tester) async {
      await render(tester, 'last', size: size, part: 7, act: sing(tester, 1));
    }, skip: !rendersScreenshots);

    testWidgets('running on without the console at $name', (tester) async {
      await render(
        tester,
        'lost',
        size: size,
        act: (console) async {
          await sing(tester, 7.4)(console);
          console.link(ConsoleLinkStatus.lost);
        },
      );
    }, skip: !rendersScreenshots);

    testWidgets('by hand without a console at $name', (tester) async {
      await render(
        tester,
        'by-hand',
        size: size,
        part: 1,
        console: WordsConsole()
          ..clock.loop = null
          ..state = const ConsoleState(),
      );
    }, skip: !rendersScreenshots);

    testWidgets('by hand without bars at $name', (tester) async {
      await render(
        tester,
        'no-bars',
        size: size,
        part: 1,
        console: WordsConsole()..transport(loopBars: 0),
      );
    }, skip: !rendersScreenshots);

    testWidgets('with no song at $name', (tester) async {
      await render(tester, 'empty', size: size, book: const SongBook());
    }, skip: !rendersScreenshots);

    testWidgets('in Spanish with large text at $name', (tester) async {
      await render(
        tester,
        'es',
        size: size,
        locale: const Locale('es'),
        textScale: 1.3,
        act: sing(tester, 7.4, start: 'Seguir desde el próximo compás'),
      );
    }, skip: !rendersScreenshots);
  }

  testWidgets('on a phone on its side', (tester) async {
    await render(
      tester,
      'on',
      size: const Size(844, 390),
      act: sing(tester, 7.4),
    );
  }, skip: !rendersScreenshots);
}
