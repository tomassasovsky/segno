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

void main() {
  group(LoopPage, () {
    // The harness's own face is twice as wide, and nothing would fit.
    setUpAll(loadScreenshotFonts);

    late LoopConsole console;

    setUp(() => console = LoopConsole());

    Future<void> pumpPage(
      WidgetTester tester, {
      // High enough to have all of it in sight.
      Size size = const Size(1194, 1400),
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

    Finder inField(String title, String text) => find.descendant(
      of: find.bySemanticsLabel(title),
      matching: find.text(text),
    );

    /// The last command that was sent with a step back.
    Command last() => console.edited.last.$1;

    for (final locale in const [Locale('en'), Locale('es')]) {
      for (final size in const [
        // High enough to have all of it in sight.
        Size(1024, 2400),
        Size(440, 2400),
        Size(360, 2400),
      ]) {
        testWidgets('cuts no text at $size in $locale', (tester) async {
          await pumpPage(tester, size: size, locale: locale);
          final settings = find.byType(SingleChildScrollView);
          expect(tester.takeException(), isNull);
          expect(clippedTexts(tester, within: settings), isEmpty);
        });
      }
    }

    for (final size in const [Size(360, 640), Size(844, 390)]) {
      testWidgets('fits at $size', (tester) async {
        await pumpPage(tester, size: size);

        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('sets when the click is heard, and what is counted in', (
      tester,
    ) async {
      await pumpPage(tester);

      for (final (field, choice, command) in const <(String, String, Command)>[
        ('Hear the click', 'Always', SetClickMode(ClickMode.playRec)),
        ('Count-in', '2 bars', SetTakeStart(countIn: 2, onSound: false)),
      ]) {
        await tap(tester, inField(field, choice));
        expect(last(), command);
      }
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
