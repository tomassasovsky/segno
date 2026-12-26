@Tags(['screenshots'])
library;

import 'package:companion/playing/playing.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:songs_repository/songs_repository.dart';

import '../helpers/helpers.dart';
import '../playing/playing_songs.dart';
import '../playing/scripted_console.dart';

/// The header as each page has it. The pages have suites of their own.
void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
    // It would lie over the way to the next song.
    WidgetsApp.debugAllowBannerOverride = false;
  });

  /// A console in the middle of the second bar.
  ScriptedConsole playing() => ScriptedConsole()
    ..rig()
    ..transport()
    ..sessions(drawnSessions, current: 's1')
    ..clock.now = 0
    ..clock.anchor(const LoopAnchor(at: 0, position: .36, lapMicros: 10000000));

  Future<void> render(
    WidgetTester tester,
    String name, {
    required Size size,
    required ScriptedConsole console,
    String songId = 'Paper Lanterns',
    Locale? locale,
    Future<void> Function()? act,
  }) async {
    tester.useScreen(size);
    final songs = await songsWith(place: PlayingPlace(songId: songId));
    await tester.pumpApp(
      BlocProvider(
        create: (_) => PlayingCubit(console: console, songs: songs),
        // The page's ground, which the plain harness covers.
        child: const CompanionGround(
          child: PlayingScaffold(child: SizedBox.expand()),
        ),
      ),
      locale: locale,
      repositories: TestRepositories(console: console, songs: songs),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await act?.call();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(
        'goldens/playing-$name-${size.width.toInt()}x'
        '${size.height.toInt()}.png',
      ),
    );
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

    testWidgets('playing at $name', (tester) async {
      await render(tester, 'on', size: size, console: playing());
    }, skip: !rendersScreenshots);

    testWidgets('with another session open at $name', (tester) async {
      await render(
        tester,
        'elsewhere',
        size: size,
        console: playing()..sessions(drawnSessions, current: 's4'),
      );
    }, skip: !rendersScreenshots);
  }

  for (final size in const [Size(1194, 834), Size(390, 844)]) {
    final name = '${size.width.toInt()}x${size.height.toInt()}';

    testWidgets('recording the first loop at $name', (tester) async {
      await render(
        tester,
        'recording',
        size: size,
        console: playing()
          ..transport(canStop: false, tempoLocked: true, loopBars: 0)
          ..clock.anchor(null),
      );
    }, skip: !rendersScreenshots);

    testWidgets('with no loops and a tempo from outside at $name', (
      tester,
    ) async {
      await render(
        tester,
        'nothing',
        size: size,
        console: playing()
          ..transport(
            playing: false,
            canPlay: false,
            loopBars: 0,
            externalClock: true,
          )
          ..clock.anchor(null),
        songId: 'A cappella',
      );
    }, skip: !rendersScreenshots);

    testWidgets('without a console at $name', (tester) async {
      await render(
        tester,
        'off',
        size: size,
        console: ScriptedConsole()
          ..state = const ConsoleState(link: ConsoleLinkStatus.lost),
        songId: 'Reprise',
      );
    }, skip: !rendersScreenshots);

    testWidgets('the question at $name', (tester) async {
      final console = playing()
        ..rig(takeArmed: true)
        ..answer = (_) =>
            const CommandAnswer.refused(CommandReason.wouldInterrupt);
      await render(
        tester,
        'question',
        size: size,
        console: console,
        songId: 'Reprise',
        act: () async {
          await tester.tap(find.bySemanticsLabel('Next song'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        },
      );
    }, skip: !rendersScreenshots);

    testWidgets('in Spanish at $name', (tester) async {
      await render(
        tester,
        'es',
        size: size,
        locale: const Locale('es'),
        console: playing()
          ..transport(externalClock: true)
          ..sessions(drawnSessions, current: 's4'),
      );
    }, skip: !rendersScreenshots);
  }
}
