import 'package:companion/app/router/routes.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:songs_repository/songs_repository.dart';

import '../../helpers/helpers.dart';
import '../playing_songs.dart';
import '../scripted_console.dart';

class _MockGoRouter extends Mock implements GoRouter;

const Size _tablet = Size(1194, 834);
const Size _phone = Size(440, 956);

/// A loop of [bars] bars, each a second long, that was at its start at 0.
LoopAnchor _loop(int bars) => LoopAnchor(
  at: 0,
  position: 0,
  lapMicros: bars * Duration.microsecondsPerSecond,
);

void main() {
  group(PlayingScaffold, () {
    // The harness's own face is twice as wide, and nothing would fit.
    setUpAll(loadScreenshotFonts);

    late ScriptedConsole console;
    late _MockGoRouter router;

    setUp(() {
      router = _MockGoRouter();
      when(() => router.push<void>(any())).thenAnswer((_) async {});
      console = ScriptedConsole()
        ..rig()
        ..transport()
        ..sessions(drawnSessions, current: 's1');
    });

    /// Shows [child] in the scaffold, with the player at [songId]. A page that
    /// lies under another tab goes [under] it.
    Future<void> pumpScaffold(
      WidgetTester tester, {
      String songId = 'Paper Lanterns',
      SongBook? book,
      Size size = _tablet,
      Widget? under,
      Locale? locale,
    }) async {
      tester.useScreen(size);
      final songs = await songsWith(
        book: book,
        place: PlayingPlace(songId: songId),
      );
      // The songs are kept a moment later.
      addTearDown(() => tester.pump(const Duration(seconds: 1)));
      const page = PlayingScaffold(child: Text('the page'));
      await tester.pumpApp(
        InheritedGoRouter(
          goRouter: router,
          child: BlocProvider(
            create: (_) => PlayingCubit(console: console, songs: songs),
            child: under == null
                ? page
                : Stack(
                    children: [
                      page,
                      Offstage(child: TickerMode(enabled: false, child: under)),
                    ],
                  ),
          ),
        ),
        locale: locale,
        repositories: TestRepositories(console: console, songs: songs),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    CompanionTap tapOn(WidgetTester tester, String text) => tester.widget(
      find.ancestor(of: find.text(text), matching: find.byType(CompanionTap)),
    );

    for (final (name, size) in const [('tablet', _tablet), ('phone', _phone)]) {
      testWidgets('shows the song, its place and the page on a $name', (
        tester,
      ) async {
        await pumpScaffold(tester, songId: 'Reprise', size: size);

        expect(find.text('Reprise'), findsOneWidget);
        expect(find.text('Song 2 of 4'), findsOneWidget);
        expect(find.text('96'), findsOneWidget);
        expect(find.text('the page'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('cuts no text at a scale of 1.3 on a $name', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        console
          ..transport(canStop: false, tempoLocked: true, externalClock: true)
          ..sessions(drawnSessions, current: 's4');

        await pumpScaffold(tester, size: size);

        expect(find.text('Open Paper Lanterns'), findsOneWidget);
        expect(clippedTexts(tester), isEmpty);
      });
    }

    testWidgets('goes to the next song and back', (tester) async {
      await pumpScaffold(tester);

      await tester.tap(find.bySemanticsLabel('Next song'));
      await tester.pumpAndSettle();
      expect(find.text('Reprise'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Song before'));
      await tester.pumpAndSettle();
      expect(find.text('Paper Lanterns'), findsOneWidget);
    });

    testWidgets('has no way back from the first song', (tester) async {
      await pumpScaffold(tester);

      expect(
        tester.getSemantics(find.bySemanticsLabel('Song before')),
        isSemantics(isButton: true, isEnabled: false),
      );
    });

    testWidgets('leads to the connection from the name', (tester) async {
      await pumpScaffold(tester);

      await tester.tap(find.text('Paper Lanterns'));

      verify(() => router.push<void>(const ConnectRoute().location)).called(1);
    });

    testWidgets('stops the music', (tester) async {
      await pumpScaffold(tester);

      await tester.tap(find.text('Stop'));

      expect(console.sent, const [Stop()]);
    });

    testWidgets('says why Stop does nothing while the first loop records', (
      tester,
    ) async {
      console.transport(canStop: false);
      await pumpScaffold(tester);

      expect(find.text('Segno is recording'), findsOneWidget);
      expect(tapOn(tester, 'Stop').onTap, isNull);
      expect(
        tester.getSemantics(find.text('Stop')),
        isSemantics(
          isButton: true,
          isEnabled: false,
          hint: 'Segno is recording',
        ),
      );
    });

    testWidgets('says why Play does nothing without a loop', (tester) async {
      console.transport(playing: false, canPlay: false);
      await pumpScaffold(tester);

      expect(find.text('No loops to play'), findsOneWidget);
      expect(tapOn(tester, 'Play').onTap, isNull);
    });

    testWidgets('keeps the place of the song without a console', (
      tester,
    ) async {
      console.state = const ConsoleState(link: ConsoleLinkStatus.lost);
      await pumpScaffold(tester);

      expect(find.text('Song 1 of 4'), findsOneWidget);
      expect(
        tester.getSemantics(find.text('Stop')),
        isSemantics(isEnabled: false, hint: 'Segno is off'),
      );
      expect(tester.widget<StatusDot>(find.byType(StatusDot)).on, isFalse);
    });

    testWidgets('steps the tempo and takes it back', (tester) async {
      await pumpScaffold(tester);
      console.steps(1);
      await tester.pump();

      await tester.tap(find.bySemanticsLabel('Faster'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(console.holds.single.turned, const [SetTempo(97)]);

      await tester.tap(find.bySemanticsLabel('Undo'));
      await tester.pump();
      expect(console.undos, 1);
    });

    for (final (external, reason) in const [
      (false, 'Set by the loops'),
      (true, 'Set by another device'),
    ]) {
      testWidgets('shows a lock on a held tempo: $reason', (tester) async {
        await pumpScaffold(tester);
        final stepper = tester.getRect(find.byType(CompanionStepper));

        console.transport(tempoLocked: true, externalClock: external);
        await tester.pump();
        await tester.pump();

        expect(find.text(reason), findsOneWidget);
        expect(find.bySemanticsLabel('96 BPM. $reason'), findsOneWidget);
        expect(find.byType(CompanionStepper), findsNothing);
        // Nothing beside it may jump from under a finger.
        expect(
          tester.getRect(find.bySemanticsLabel('Undo')).left - stepper.right,
          closeTo(8, 1),
        );
      });
    }

    testWidgets('offers the session of the song', (tester) async {
      console.sessions(drawnSessions, current: 's4');
      await pumpScaffold(tester);

      expect(find.text('Segno has Blue Room open'), findsOneWidget);
      await tester.tap(find.text('Open Paper Lanterns'));

      expect(console.sent, const [OpenSession('s1')]);
    });

    group('the question', () {
      setUp(
        () =>
            console.answer = (command) =>
                command is OpenSession && !command.interrupt
                ? const CommandAnswer.refused(CommandReason.wouldInterrupt)
                : const CommandAnswer.ok(),
      );

      testWidgets('names the recording, and a yes opens the session', (
        tester,
      ) async {
        console.rig(takeArmed: true);
        await pumpScaffold(tester, songId: 'Reprise');

        await tester.tap(find.bySemanticsLabel('Next song'));
        await tester.pumpAndSettle();
        expect(
          find.text(
            'Segno is recording. Opening Night Bus ends this recording.',
          ),
          findsOneWidget,
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        expect(console.sent.last, const OpenSession('s2', interrupt: true));
        expect(find.byType(CompanionDialog), findsNothing);
        expect(find.text('Night Bus'), findsOneWidget);
      });

      testWidgets('leaves all as it is when it is closed', (tester) async {
        await pumpScaffold(tester, songId: 'Reprise');

        for (var time = 0; time < 2; time++) {
          await tester.tap(find.bySemanticsLabel('Next song'));
          await tester.pumpAndSettle();
          expect(
            find.text('Opening Night Bus stops the music.'),
            findsOneWidget,
          );
          // Beside the dialog.
          await tester.tapAt(const Offset(5, 400));
          await tester.pumpAndSettle();
          expect(find.byType(CompanionDialog), findsNothing);
        }

        expect(console.sent, const [OpenSession('s2'), OpenSession('s2')]);
        expect(find.text('Reprise'), findsOneWidget);
      });

      testWidgets('comes once, though the page of another tab is there too', (
        tester,
      ) async {
        await pumpScaffold(
          tester,
          songId: 'Reprise',
          under: const PlayingScaffold(child: SizedBox()),
        );

        await tester.tap(find.bySemanticsLabel('Next song'));
        await tester.pumpAndSettle();

        expect(find.byType(CompanionDialog), findsOneWidget);
      });
    });

    testWidgets('cuts no Spanish on a small phone', (tester) async {
      console
        ..transport(playing: false)
        ..sessions(drawnSessions, current: 's4');

      await pumpScaffold(
        tester,
        locale: const Locale('es'),
        size: const Size(360, 780),
      );

      expect(find.text('Tocar'), findsOneWidget);
      expect(find.text('Abrir Paper Lanterns'), findsOneWidget);
      expect(clippedTexts(tester), isEmpty);
    });

    testWidgets('speaks Spanish', (tester) async {
      await pumpScaffold(tester, locale: const Locale('es'));

      expect(find.text('Canción 1 de 4'), findsOneWidget);
      expect(find.text('Parar'), findsOneWidget);
    });
  });

  group(BarStrip, () {
    /// How many bars are full.
    double passed(WidgetTester tester) => tester
        .widgetList<CustomPaint>(
          find.descendant(
            of: find.byType(BarStrip),
            matching: find.byType(CustomPaint),
          ),
        )
        .map((paint) => paint.painter)
        .whereType<BarStripPainter>()
        .single
        .passed
        .value;

    testWidgets('runs on from the anchor with nothing new from the console', (
      tester,
    ) async {
      var now = 0;
      await tester.pumpApp(BarStrip(bars: 4, loop: _loop(4), now: () => now));

      now = 1500000;
      await tester.pump();
      expect(passed(tester), closeTo(1.5, .001));

      // One frame after a long time without any, in the next round.
      now = 7000000;
      await tester.pump();
      expect(passed(tester), closeTo(3, .001));
    });

    testWidgets('goes back to the start when the loop stops, and rests', (
      tester,
    ) async {
      Widget strip(LoopAnchor? loop) =>
          BarStrip(bars: 4, loop: loop, now: () => 1500000);
      await tester.pumpApp(strip(_loop(4)));
      expect(passed(tester), closeTo(1.5, .001));

      await tester.pumpApp(
        strip(
          const LoopAnchor(
            at: 0,
            position: .5,
            lapMicros: 4000000,
            running: false,
          ),
        ),
      );
      expect(passed(tester), 0);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('fills a whole bar at a time without motion', (tester) async {
      var now = 1100000;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pumpApp(BarStrip(bars: 4, loop: _loop(4), now: () => now));
      expect(passed(tester), 2);

      now = 1900000;
      await tester.pump();
      expect(passed(tester), 2);

      now = 2100000;
      await tester.pump();
      expect(passed(tester), 3);
    });
  });
}
