@Tags(['screenshots'])
library;

import 'package:companion/songs/view/session_button.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:songs_repository/songs_repository.dart';

import '../connect/test_console.dart';
import '../helpers/helpers.dart';
import '../songs/planned_songs.dart';

void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
    WidgetsApp.debugAllowBannerOverride = false;
  });

  /// Renders Songs once [act] has brought it to its state.
  Future<void> render(
    WidgetTester tester,
    String name, {
    required Size size,
    SongBook? book,
    bool isConnected = true,
    Locale? locale,
    Future<void> Function()? act,
  }) async {
    tester.useScreen(size);
    if (locale != null) {
      tester.platformDispatcher.localesTestValue = [locale];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    }
    final console = isConnected ? TestConsole(isKnown: true) : null;
    final songs = await plannedSongs(book: book);
    await tester.pumpWholeApp(
      repositories: TestRepositories(
        console: console?.repository,
        songs: songs,
      ),
    );
    await act?.call();
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(
        'goldens/songs-$name-${size.width.toInt()}x'
        '${size.height.toInt()}.png',
      ),
    );
    await console?.close(tester);
    // The songs are kept a moment after a change, and a message goes away.
    await tester.pump(const Duration(seconds: 7));
    await tester.pump(const Duration(seconds: 1));
  }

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
    final isPhone = size.width < kWideWidth;

    Future<void> open(WidgetTester tester, String song) async {
      await tester.tap(find.text(song).first);
      await tester.pumpAndSettle();
    }

    testWidgets('the set at $name', (tester) async {
      await render(tester, 'set', size: size);
    }, skip: !rendersScreenshots);

    testWidgets('a song at $name', (tester) async {
      await render(
        tester,
        'song',
        size: size,
        act: () async {
          await open(tester, 'Paper Lanterns');
          await tester.tap(find.text('Verse').first);
        },
      );
    }, skip: !rendersScreenshots);

    testWidgets('no song yet at $name', (tester) async {
      await render(
        tester,
        'first',
        size: size,
        book: const SongBook(),
        isConnected: false,
      );
    }, skip: !rendersScreenshots);

    if (size != const Size(1194, 834) && size != const Size(390, 844)) continue;

    testWidgets('a session that is not there at $name', (tester) async {
      await render(
        tester,
        'gone',
        size: size,
        act: () => open(tester, 'Slow Tide'),
      );
    }, skip: !rendersScreenshots);

    testWidgets('the sessions to choose from at $name', (tester) async {
      await render(
        tester,
        'sessions',
        size: size,
        act: () async {
          await open(tester, 'Paper Lanterns');
          await tester.tap(find.byType(SessionButton));
        },
      );
    }, skip: !rendersScreenshots);

    testWidgets('no sessions without a console at $name', (tester) async {
      await render(
        tester,
        'sessions-off',
        size: size,
        isConnected: false,
        act: () async {
          await open(tester, 'Salt and Copper');
          await tester.tap(find.byType(SessionButton));
        },
      );
    }, skip: !rendersScreenshots);

    testWidgets('removing a song at $name', (tester) async {
      await render(
        tester,
        'remove',
        size: size,
        act: () async {
          await open(tester, 'Night Bus');
          await tester.tap(find.bySemanticsLabel('Remove Night Bus'));
        },
      );
    }, skip: !rendersScreenshots);

    testWidgets('naming a new song at $name', (tester) async {
      await render(
        tester,
        'new',
        size: size,
        act: () => tester.tap(find.text('New song')),
      );
    }, skip: !rendersScreenshots);

    testWidgets('a song just added to the set at $name', (tester) async {
      await render(
        tester,
        'added',
        size: size,
        act: () => tester.tap(
          find.bySemanticsLabel('Add Idea from Tuesday to the set'),
        ),
      );
    }, skip: !rendersScreenshots);

    testWidgets('a song in Spanish at $name', (tester) async {
      await render(
        tester,
        'es',
        size: size,
        locale: const Locale('es'),
        act: isPhone ? () => open(tester, 'Night Bus') : null,
      );
    }, skip: !rendersScreenshots);
  }
}
