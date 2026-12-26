import 'package:companion/beat/beat.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';
import '../../playing/playing_songs.dart';
import '../beat_console.dart';

const Size _tablet = Size(1194, 834);
const Size _phone = Size(440, 956);

void main() {
  group(BeatPage, () {
    // The harness's own face is twice as wide, and nothing would fit.
    setUpAll(loadScreenshotFonts);

    late BeatConsole console;

    setUp(() => console = BeatConsole());

    Future<void> pumpPage(
      WidgetTester tester, {
      Size size = _tablet,
      Locale? locale,
    }) async {
      tester.useScreen(size);
      final songs = await songsWith();
      // The songs are kept a moment later.
      addTearDown(() => tester.pump(const Duration(seconds: 1)));
      await tester.pumpApp(
        BlocProvider(
          create: (_) => PlayingCubit(console: console, songs: songs),
          child: const BeatPage(),
        ),
        locale: locale,
        repositories: TestRepositories(console: console, songs: songs),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> tap(WidgetTester tester, String text) async {
      await tester.tap(find.text(text).last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    List<int> hits() => [
      for (final command in console.sent)
        if (command case HitPad(:final note)) note,
    ];

    for (final (name, size) in const [
      ('tablet', _tablet),
      ('phone', _phone),
      ('small phone', Size(360, 640)),
      ('phone on its side', Size(844, 390)),
    ]) {
      testWidgets('shows four pads for a kit of the console on a $name', (
        tester,
      ) async {
        await pumpPage(tester, size: size);

        for (final pad in ['Hats', 'Clap', 'Kick', 'Snare']) {
          expect(find.text(pad), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      });

      testWidgets('shows eight for a kit of samples on a $name, each with its '
          'note', (tester) async {
        console.instruments(const [sampleKit]);
        await pumpPage(tester, size: size);

        for (var pad = 1; pad <= 8; pad++) {
          await tester.tap(find.text('Pad $pad'));
        }
        await tester.pump(const Duration(seconds: 1));

        expect(hits(), [for (final pad in samplePads) pad.note]);
        expect(tester.takeException(), isNull);
      });
    }

    for (final locale in const [Locale('en'), Locale('es')]) {
      for (final size in const [_tablet, _phone]) {
        testWidgets('cuts no text at a scale of 1.3 at $size in $locale', (
          tester,
        ) async {
          tester.platformDispatcher.textScaleFactorTestValue = 1.3;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          console
            ..signature(isLocked: true)
            ..input(32, muted: true);
          await pumpPage(tester, size: size, locale: locale);

          expect(await clippedTextsAtScrollEnds(tester), isEmpty);
          expect(tester.takeException(), isNull);
        });
      }
    }

    group('a hit', () {
      testWidgets('is sent when the finger comes down', (tester) async {
        await pumpPage(tester);

        final finger = await tester.startGesture(
          tester.getCenter(find.text('Kick')),
        );
        expect(hits(), [36]);

        await finger.up();
        await tester.pump(const Duration(seconds: 1));
        expect(hits(), [36]);
      });

      testWidgets('is one for each of three fingers', (tester) async {
        await pumpPage(tester);

        final fingers = [
          for (final pad in ['Kick', 'Hats', 'Snare'])
            await tester.startGesture(tester.getCenter(find.text(pad))),
        ];
        expect(hits(), [36, 42, 38]);

        for (final finger in fingers) {
          await finger.up();
        }
        await tester.pump(const Duration(seconds: 1));
      });

      testWidgets('between two pads plays the nearest', (tester) async {
        await pumpPage(tester);
        final kick = tester.getRect(
          find.ancestor(
            of: find.text('Kick'),
            matching: find.byType(FocusRing),
          ),
        );

        await tester.tapAt(kick.centerRight + const Offset(2, 0));
        await tester.tapAt(kick.centerRight + const Offset(8, 0));
        await tester.pump(const Duration(seconds: 1));

        expect(hits(), [36, 38]);
      });

      testWidgets('ten times in 100 ms is ten hits', (tester) async {
        await pumpPage(tester);
        final kick = tester.getCenter(find.text('Kick'));

        for (var hit = 0; hit < 10; hit++) {
          await tester.tapAt(kick);
          await tester.pump(const Duration(milliseconds: 10));
        }
        await tester.pump(const Duration(seconds: 1));

        expect(hits(), List.filled(10, 36));
      });

      testWidgets('is made by a key once, however long it is held', (
        tester,
      ) async {
        await pumpPage(tester);
        Focus.of(tester.element(find.text('Clap'))).requestFocus();
        await tester.pump();

        await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
        await tester.pump(const Duration(seconds: 1));

        expect(hits(), [39]);
      });

      testWidgets('is made by a screen reader', (tester) async {
        await pumpPage(tester);
        final pad = find.semantics.byLabel('Snare');

        expect(pad, isSemantics(isButton: true, hasTapAction: true));
        tester.semantics.tap(pad);
        await tester.pump(const Duration(seconds: 1));

        expect(hits(), [38]);
      });
    });

    testWidgets('says that hits play as they arrive', (tester) async {
      await pumpPage(tester);

      expect(
        find.text('Your hits play as they arrive, not on the beat.'),
        findsOneWidget,
      );
    });

    testWidgets('says that the kit is muted instead', (tester) async {
      console.input(32, muted: true);
      await pumpPage(tester);

      expect(find.textContaining('This kit is muted'), findsOneWidget);
      expect(find.textContaining('Your hits play'), findsNothing);
    });

    testWidgets('turns the level of the kit, up to 0 dB', (tester) async {
      await pumpPage(tester);
      expect(find.text('−1.9 dB'), findsOneWidget);

      await tester.drag(find.text('Level'), const Offset(-60, 0));
      await tester.drag(find.text('Level'), const Offset(400, 0));
      await tester.pump(const Duration(seconds: 1));

      final [down, up] = console.holds;
      expect(
        down.turned.last,
        isA<SetInputLevel>()
            .having((command) => command.input, 'input', 32)
            .having((command) => command.gain, 'gain', lessThan(.8)),
      );
      expect(up.turned.last, const SetInputLevel(input: 32, gain: 1));
    });

    testWidgets('chooses the kit and its sound', (tester) async {
      console.instruments(const [drumKit, sampleKit]);
      await pumpPage(tester);

      await tap(tester, 'Drum kit');
      await tap(tester, 'Electronic drums');
      expect(
        console.edited.single.$1,
        const SetKitSound(kit: 'kit-1', sound: 'electronic-drums'),
      );

      await tap(tester, 'My samples');
      // The console could not bring the samples back.
      expect(find.text('Electronic drums'), findsNothing);
      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pump();
      expect(find.text('Pad 8'), findsOneWidget);
    });

    testWidgets('sets the time signature', (tester) async {
      await pumpPage(tester);

      await tap(tester, 'Time signature');
      expect(find.text('15/8'), findsOneWidget);
      await tap(tester, '7/8');

      expect(
        console.edited.single.$1,
        const SetSignature(numerator: 7, denominator: 8),
      );
    });

    testWidgets('says why the time signature is locked, and opens nothing', (
      tester,
    ) async {
      console.signature(isLocked: true);
      await pumpPage(tester);

      expect(find.text('Set by the loops'), findsOneWidget);
      expect(
        tester.getSemantics(
          find.bySemanticsLabel('Time signature 4/4. Set by the loops'),
        ),
        isSemantics(isButton: true, isEnabled: false),
      );
      await tap(tester, '4/4');
      expect(find.byType(CompanionDialog), findsNothing);
    });

    testWidgets('takes no time signature once a loop holds it while the '
        'choices are open', (tester) async {
      await pumpPage(tester);
      await tap(tester, 'Time signature');

      console.signature(isLocked: true);
      await tester.pump();
      await tap(tester, '3/4');

      expect(
        find.descendant(
          of: find.byType(CompanionDialog),
          matching: find.text('Set by the loops'),
        ),
        findsOneWidget,
      );
      expect(console.edited, isEmpty);
    });

    testWidgets('sets the click and its level', (tester) async {
      await pumpPage(tester);

      await tap(tester, 'Click');
      await tap(tester, 'Always');
      await tester.drag(find.text('Click level'), const Offset(-100, 0));
      await tester.pump(const Duration(seconds: 1));

      expect(console.edited.single.$1, const SetClickMode(ClickMode.playRec));
      expect(
        console.holds.single.turned.last,
        isA<SetClickLevel>().having(
          (command) => command.gain,
          'gain',
          lessThan(1),
        ),
      );
    });

    testWidgets('sets the record timing', (tester) async {
      await pumpPage(tester);

      await tap(tester, 'Record timing');
      await tap(tester, '1/8 note');

      expect(
        console.edited.single.$1,
        const SetRecordTiming(RecordTiming.eighth),
      );
    });

    testWidgets('adds a kit where there is none', (tester) async {
      console.instruments(const []);
      await pumpPage(tester, size: _phone);
      expect(find.text('Level'), findsNothing);
      expect(find.text('Time signature'), findsOneWidget);

      await tap(tester, 'Add a drum kit');

      expect(console.sent, const [AddKit('drums')]);
    });

    testWidgets('says why no kit can be added', (tester) async {
      console.instruments(const [], canAdd: false);
      await pumpPage(tester);

      expect(find.text('Add a drum kit'), findsNothing);
      expect(
        find.text('There is no room for another instrument.'),
        findsOneWidget,
      );
    });
  });
}
