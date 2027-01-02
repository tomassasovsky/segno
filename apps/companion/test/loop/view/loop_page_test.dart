import 'package:companion/loop/loop.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';
import '../../playing/playing_songs.dart';
import '../loop_console.dart';

const Size _phone = Size(440, 956);

void main() {
  group(LoopPage, () {
    // The harness's own face is twice as wide, and nothing would fit.
    setUpAll(loadScreenshotFonts);

    late LoopConsole console;

    setUp(() => console = LoopConsole());

    Future<void> pumpPage(
      WidgetTester tester, {
      // High enough to have all of it in sight.
      Size size = const Size(1194, 2000),
      Locale? locale,
    }) async {
      tester.useScreen(size);
      final songs = await songsWith();
      // The songs are kept a moment later.
      addTearDown(() => tester.pump(const Duration(seconds: 1)));
      await tester.pumpApp(
        BlocProvider(
          create: (_) => PlayingCubit(console: console, songs: songs),
          child: const LoopPage(),
        ),
        locale: locale,
        repositories: TestRepositories(console: console, songs: songs),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> tap(WidgetTester tester, Finder target) async {
      await tester.tap(target);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    Finder tile(String number) =>
        find.descendant(of: find.byType(LoopView), matching: find.text(number));

    Finder inField(String title, String text) => find.descendant(
      of: find.bySemanticsLabel(title),
      matching: find.text(text),
    );

    /// The last command that was sent with a step back.
    Command last() => console.edited.last.$1;

    for (final locale in const [Locale('en'), Locale('es')]) {
      for (final size in const [
        // High enough to have all of it in sight.
        Size(1024, 3200),
        Size(440, 3200),
        Size(360, 3200),
      ]) {
        testWidgets('cuts no text at $size in $locale, for all tracks and for '
            'one', (tester) async {
          console
            ..recording(
              ownTimings: {0: RecordTiming.quarter},
              ownBars: {0: 8},
              ownFades: {0: 50},
            )
            ..playback(
              ownOnce: {0: true},
              ownFollows: {0: true},
              ownPitches: {0: PitchMode.unchanged},
              ownQuantizes: {0: const LoopQuantize(LoopQuantizeNote.quarter)},
            )
            ..fade()
            ..directions();
          await pumpPage(tester, size: size, locale: locale);
          final settings = find.byType(SingleChildScrollView);
          expect(tester.takeException(), isNull);
          expect(clippedTexts(tester, within: settings), isEmpty);

          await tap(tester, tile('1'));
          expect(tester.takeException(), isNull);
          expect(clippedTexts(tester, within: settings), isEmpty);
        });
      }
    }

    for (final size in const [Size(360, 640), Size(844, 390)]) {
      testWidgets('fits at $size', (tester) async {
        await pumpPage(tester, size: size);
        await tap(tester, tile('1'));

        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('sets each setting of all tracks', (tester) async {
      await pumpPage(tester);

      for (final (field, choice, command) in const <(String, String, Command)>[
        ('New takes start', 'Next bar', SetRecordTiming(RecordTiming.bar)),
        ('New takes start', '1/8 note', SetRecordTiming(RecordTiming.eighth)),
        (
          'Recording starts on',
          'First sound',
          SetTakeStart(countIn: 0, onSound: true),
        ),
        ('Second Rec/Play press', 'Overdubs', SetSecondPress(overdubs: true)),
        ('First loop length', 'Set', SetLoopLength(bars: 4)),
        ('Hear the click', 'Always', SetClickMode(ClickMode.playRec)),
        ('Count-in', '2 bars', SetTakeStart(countIn: 2, onSound: false)),
        ('Track start', 'Aligned', SetTrackStart(TrackStart.aligned)),
        ('Track stop', 'End', SetTrackStop(TrackStop.end)),
        ('Stop in Tracks mode', 'Stops', SetStopInTracks(StopInTracks.stop)),
        ('Loops play', 'Once', SetPlaysOnce(once: true)),
        (
          'When the tempo changes',
          'Loops keep their speed',
          SetFollowsTempo(follows: false),
        ),
        ('Pitch', 'Follows speed', SetPitchMode(pitch: PitchMode.followsSpeed)),
        (
          'Quantize',
          '1/8T',
          SetQuantize(quantize: LoopQuantize(LoopQuantizeNote.eighthTriplet)),
        ),
      ]) {
        await tap(tester, inField(field, choice));
        expect(last(), command);
      }
    });

    testWidgets('opens at the top for one track, whose own settings a tap '
        'takes away', (tester) async {
      console.recording(ownTimings: {2: RecordTiming.quarter});
      await pumpPage(tester, size: _phone);
      await tester.drag(
        find.byType(SingleChildScrollView).first,
        const Offset(0, -600),
      );
      await tester.pump();

      await tap(tester, tile('3'));
      expect(find.text('Recording'), findsOneWidget);
      expect(find.text('Tempo and click'), findsNothing);
      expect(find.text('Use default'), findsOneWidget);

      await tap(tester, find.text('Use default'));
      expect(last(), const SetTrackTiming(channel: 2, timing: null));
      console.recording();
      await tester.pump();
      await tester.pump();
      expect(find.text('Use default'), findsNothing);
    });

    testWidgets('counts on a tablet what each track has of its own', (
      tester,
    ) async {
      console.recording(
        ownTimings: {2: RecordTiming.quarter},
        ownFades: {2: 50},
      );
      await pumpPage(tester);

      expect(find.text('2 of its own'), findsOneWidget);
      expect(find.text('Defaults'), findsNWidgets(7));
    });

    testWidgets('lets the track record an input', (tester) async {
      await pumpPage(tester);
      await tap(tester, tile('3'));
      await tap(tester, inField('Records from', 'Guitar'));

      expect(last(), const SetInputRecords(input: 1, channel: 2, on: true));
    });

    testWidgets('has where the track plays, how long it fades and which way it '
        'plays', (tester) async {
      console
        ..fade()
        ..directions();
      await pumpPage(tester);
      for (final title in ['Plays in', 'Fade time', 'Direction']) {
        expect(find.text(title), findsNothing);
      }

      await tap(tester, tile('3'));
      expect(find.text('Starting and stopping'), findsNothing);
      await tap(tester, inField('Plays in', 'Monitor'));
      expect(
        console.sent.last,
        const SetPlaysIn(source: 'track:2', output: 1, on: true),
      );
      await tap(tester, inField('Fade time', 'Seconds'));
      expect(last(), const SetFadeUnit(FadeUnit.seconds));
      await tap(tester, inField('Direction', 'Reverse'));
      expect(last(), const SetTrackReversed(channel: 2, reversed: true));

      await tap(tester, tile('4'));
      await tap(tester, inField('Direction', 'Reverse'));
      expect(last(), const SetTrackReversed(channel: 3, reversed: true));
    });

    testWidgets('leaves the pitch alone while loops keep their speed', (
      tester,
    ) async {
      console.playback(follows: false, ownPitches: {2: PitchMode.followsSpeed});
      await pumpPage(tester);
      await tap(tester, tile('3'));
      expect(find.text('Use default'), findsNothing);
      await tap(tester, inField('Pitch', 'Follows speed'));

      expect(console.edited, isEmpty);
    });

    testWidgets('turns how far notes move only while they do', (tester) async {
      await pumpPage(tester);
      expect(find.text('Amount'), findsNothing);

      console.playback(quantize: const LoopQuantize(LoopQuantizeNote.eighth));
      await tester.pump();
      await tester.pump();
      final slider = find.bySemanticsLabel('Amount');
      await tester.dragFrom(
        tester.getCenter(slider),
        Offset(-tester.getSize(slider).width * .1, 0),
      );
      await tester.pump();

      final hold = console.holds.single;
      expect(hold.released, isTrue);
      expect(
        hold.turned.cast<SetQuantize>().map((to) => to.quantize!.amount % 5),
        everyElement(0),
      );
    });

    for (final (missing, why) in const [
      (MissingBeat.song, 'Song mode has no shared beat'),
      (MissingBeat.free, 'Free mode has no shared beat'),
      (MissingBeat.tempoSyncOff, 'Tempo sync is off in this session'),
    ]) {
      testWidgets('says why notes cannot move: $missing', (tester) async {
        console.playback(
          quantize: const LoopQuantize(LoopQuantizeNote.eighth),
          missingBeat: missing,
        );
        await pumpPage(tester);

        expect(find.textContaining(why), findsOneWidget);
        expect(find.text('Amount'), findsNothing);
        await tap(tester, inField('Quantize', '1/4'));
        expect(console.edited, isEmpty);
      });
    }

    for (final (end, help) in const [
      (FirstLoopEnd.byItself, 'It ends by itself after 8 bars.'),
      (FirstLoopEnd.needsTempo, 'With no tempo yet, press Rec/Play to end it.'),
      (
        FirstLoopEnd.needsClick,
        'With the click off, press Rec/Play to end it.',
      ),
      (FirstLoopEnd.byPress, 'Press Rec/Play again to end it.'),
    ]) {
      testWidgets('says how a loop of a set length ends: $end', (tester) async {
        console.recording(bars: 8, end: end);
        await pumpPage(tester);

        expect(find.text(help), findsOneWidget);
      });
    }

    testWidgets('steps the bars only while the length is set', (tester) async {
      await pumpPage(tester);
      await tap(tester, find.bySemanticsLabel('More bars'));
      expect(console.holds, isEmpty);

      console.recording(bars: 8);
      await tester.pump();
      await tester.pump();
      await tap(tester, find.bySemanticsLabel('More bars'));
      expect(console.holds.single.turned, const [SetLoopLength(bars: 9)]);
    });

    testWidgets('changes no length of one track in Multi, and says why', (
      tester,
    ) async {
      console
        ..rig()
        ..recording(bars: 8);
      await pumpPage(tester);
      await tap(tester, tile('3'));

      expect(find.text('Multi shares one length.'), findsOneWidget);
      await tap(tester, inField('First loop length', 'Auto'));
      await tap(tester, find.bySemanticsLabel('More bars'));
      expect(console.edited, isEmpty);
      expect(console.holds, isEmpty);
    });

    testWidgets('turns how much older layers fade in steps of 5 %', (
      tester,
    ) async {
      await pumpPage(tester);
      expect(find.text('Keep them all'), findsOneWidget);

      final slider = find.bySemanticsLabel('Fade them by');
      await tester.dragFrom(
        tester.getCenter(slider),
        Offset(tester.getSize(slider).width * .1, 0),
      );
      await tester.pump();

      final hold = console.holds.single;
      expect(hold.released, isTrue);
      expect(
        hold.turned.cast<SetLayerFade>().map((to) => to.percent! % 5),
        everyElement(0),
      );
    });

    testWidgets('has the level, the pan and the outputs of the click while it '
        'is heard', (tester) async {
      await pumpPage(tester);
      for (final label in ['Volume', 'Pan', 'Plays on']) {
        expect(find.text(label), findsOneWidget);
      }
      await tap(tester, find.text('Monitor'));
      expect(
        console.sent.last,
        const SetPlaysIn(source: 'click', output: 1, on: true),
      );

      console.click(mode: ClickMode.off);
      await tester.pump();
      await tester.pump();
      for (final label in ['Volume', 'Pan', 'Plays on']) {
        expect(find.text(label), findsNothing);
      }
    });

    testWidgets('moves the click out of the middle with one key', (
      tester,
    ) async {
      await pumpPage(tester);
      Focus.of(tester.element(find.text('Pan'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);

      final to = console.holds.single.turned.single as SetClickPan;
      expect(to.pan, closeTo(.04, .001));
    });

    group('the tempo', () {
      Future<void> type(WidgetTester tester, String text) async {
        await tap(tester, find.bySemanticsLabel(RegExp('Type the tempo')));
        await tester.enterText(find.byType(EditableText), text);
        await tap(
          tester,
          find.descendant(
            of: find.byType(CompanionDialog),
            matching: find.text('Set'),
          ),
        );
      }

      testWidgets('is set to what is typed, also with a comma', (tester) async {
        await pumpPage(tester);
        await type(tester, '120,5');

        expect(last(), const SetTempo(120.5));
        expect(find.byType(CompanionDialog), findsNothing);
      });

      for (final text in const ['29', '301', '', '1.2.3']) {
        testWidgets('is not set to "$text", and the question stays', (
          tester,
        ) async {
          await pumpPage(tester);
          await type(tester, text);

          expect(find.text('Tempo goes from 30 to 300'), findsOneWidget);
          expect(find.byType(CompanionDialog), findsOneWidget);
          expect(console.edited, isEmpty);
          await tester.pump(const Duration(seconds: 10));
        });
      }

      testWidgets('is asked for no longer when another device sets it', (
        tester,
      ) async {
        await pumpPage(tester);
        await tap(tester, find.bySemanticsLabel(RegExp('Type the tempo')));
        expect(find.byType(CompanionDialog), findsOneWidget);

        console.transport(tempoLocked: true, externalClock: true);
        await tester.pumpAndSettle();
        expect(find.byType(CompanionDialog), findsNothing);
      });

      testWidgets('is cleared, and the page says so', (tester) async {
        await pumpPage(tester);
        await tap(tester, find.text('Clear'));

        expect(last(), const SetTempo(0));
        expect(
          find.text('Tempo cleared. The next first loop sets it.'),
          findsOneWidget,
        );
        await tester.pump(const Duration(seconds: 10));
      });

      for (final (isOther, why) in const [
        (false, 'Set by the loops'),
        (true, 'Set by another device'),
      ]) {
        testWidgets('does not change while it is held: $why', (tester) async {
          console.transport(tempoLocked: true, externalClock: isOther);
          await pumpPage(tester);
          expect(
            find.descendant(
              of: find.byType(LoopView),
              matching: find.text(why),
            ),
            findsOneWidget,
          );

          await tester.tap(find.bySemanticsLabel(RegExp('Type the tempo')));
          await tester.tap(find.text('Clear'));
          await tester.tap(find.text('4/4 time'));
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.byType(CompanionDialog), findsNothing);
          expect(console.edited, isEmpty);
        });
      }

      testWidgets('has its time signature beside it', (tester) async {
        await pumpPage(tester);
        await tap(tester, find.text('4/4 time'));
        await tap(tester, find.text('7/8'));

        expect(last(), const SetSignature(numerator: 7, denominator: 8));
      });

      testWidgets('reads the loop as half or as twice its bars, where the '
          'console can', (tester) async {
        console.transport(canDouble: true);
        await pumpPage(tester);
        await tap(tester, find.text('÷2'));
        expect(console.edited, isEmpty);

        await tap(tester, find.text('×2'));
        expect(console.sent.last, const ScaleLoopBars(twice: true));
      });
    });
  });
}
