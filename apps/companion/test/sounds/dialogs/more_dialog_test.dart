import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/sounds/board/sound_board.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/dialogs/more_dialog.dart';
import 'package:companion/sounds/dialogs/spot_fade.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';
import '../pump_sounds.dart';
import '../sounds_console.dart';

const _tablet = Size(1194, 834);
const _phone = Size(390, 844);

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Finder inDialog(Finder what) =>
      find.descendant(of: find.byType(MoreDialog), matching: what);

  Finder choice(String word) =>
      inDialog(find.widgetWithText(CompanionTap, word));

  bool? isChosen(WidgetTester tester, String word) {
    final tap = tester.widget<CompanionTap>(choice(word));
    return tap.selected ?? tap.toggled;
  }

  String nameIn(WidgetTester tester) => tester
      .widget<TextField>(inDialog(find.byType(TextField)))
      .controller!
      .text;

  group(MoreDialog, () {
    late SoundsConsole console;

    setUp(
      () => console = SoundsConsole()
        ..sharedBoards()
        ..listen()
        ..spotSettings(
          own: {0: 2},
          empty: {1},
          trails: {'input:0': Trails.on, 'track:0': Trails.mixed},
        )
        ..footswitches(
          turns: {'console:0': const FootswitchTurn(chain: 'track:0')},
        ),
    );

    Future<void> open(
      WidgetTester tester, {
      BoardPlace spot = const BoardPlace.input(0),
      Size size = _tablet,
      Locale? locale,
    }) async {
      await tester.pumpSounds(console, size: size, locale: locale);
      tester.element(find.byType(SoundBoard)).read<SoundsCubit>().choose(spot);
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byType(MoreButton));
      await tester.pumpAndSettle();
    }

    testWidgets('has nothing for all tracks', (tester) async {
      await tester.pumpSounds(console, size: _tablet);
      expect(find.byType(CompanionButton), findsWidgets);
      expect(find.bySemanticsLabel(l10n.more('Vocal mic')), findsOneWidget);
      await tester.tapTile(l10n.soundsAllTracksTile);
      expect(find.bySemanticsLabel(RegExp('More for')), findsNothing);
    });

    for (final (name, spot, rows) in [
      (
        'an input',
        const BoardPlace.input(0),
        [
          l10n.morePlugged,
          l10n.moreName,
          l10n.moreTrails,
          l10n.footswitchTitle,
        ],
      ),
      (
        'a track',
        const BoardPlace.track(0),
        [
          l10n.moreName,
          l10n.moreRecordsFrom,
          l10n.moreFadeTime,
          l10n.moreDirection,
          l10n.moreTrails,
          l10n.footswitchTitle,
        ],
      ),
      (
        'an output',
        const BoardPlace.output(0),
        [l10n.moreName, l10n.footswitchTitle],
      ),
      (
        'a track without pedals',
        const BoardPlace.track(2),
        [
          l10n.moreName,
          l10n.moreRecordsFrom,
          l10n.moreFadeTime,
          l10n.moreDirection,
          l10n.footswitchTitle,
        ],
      ),
    ]) {
      testWidgets('has what there is to set for $name', (tester) async {
        await open(tester, spot: spot);

        expect([
          for (final title in [
            l10n.morePlugged,
            l10n.moreName,
            l10n.moreRecordsFrom,
            l10n.moreFadeTime,
            l10n.moreDirection,
            l10n.moreTrails,
            l10n.footswitchTitle,
          ])
            if (inDialog(find.text(title)).evaluate().isNotEmpty) title,
        ], rows);
      });
    }

    testWidgets('asks an older console for nothing that it does not know', (
      tester,
    ) async {
      console = SoundsConsole();
      await open(tester, spot: const BoardPlace.track(0));

      expect(inDialog(find.text(l10n.moreRecordsFrom)), findsOneWidget);
      for (final title in [
        l10n.moreFadeTime,
        l10n.moreDirection,
        l10n.moreTrails,
        l10n.footswitchTitle,
      ]) {
        expect(inDialog(find.text(title)), findsNothing);
      }
    });

    testWidgets('puts a board on a footswitch and takes it off', (
      tester,
    ) async {
      await open(tester, spot: const BoardPlace.output(0));
      expect(isChosen(tester, l10n.footswitchNone), isTrue);

      await tester.tap(choice('3'));
      console.footswitches(
        turns: {'console:2': const FootswitchTurn(chain: 'output:0')},
      );
      await tester.pump();
      await tester.pump();
      expect(isChosen(tester, '3'), isTrue);
      expect(isChosen(tester, l10n.footswitchNone), isFalse);

      await tester.tap(choice(l10n.footswitchNone));
      expect(console.sent, const [
        SetFootswitch(chain: 'output:0', to: 'console:2'),
        SetFootswitch(chain: 'output:0', to: null),
      ]);
    });

    testWidgets('has its own footswitch for a track, which is never '
        'without', (tester) async {
      await open(tester, spot: const BoardPlace.track(0));
      expect(isChosen(tester, '1'), isTrue);
      expect(choice(l10n.footswitchNone), findsNothing);
    });

    group('the name', () {
      Future<void> write(WidgetTester tester, String name) async {
        await tester.enterText(inDialog(find.byType(TextField)), name);
        await tester.pump();
      }

      testWidgets('is sent once when the player is done with it', (
        tester,
      ) async {
        await open(tester);
        await write(tester, '  Ana ');
        expect(console.sent, isEmpty);

        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        await tester.tap(find.bySemanticsLabel(l10n.close));
        await tester.pumpAndSettle();

        expect(find.byType(MoreDialog), findsNothing);
        expect(console.sent, const [RenameSpot(spot: 'input:0', name: 'Ana')]);
      });

      testWidgets('is sent when the dialog closes while it is written', (
        tester,
      ) async {
        await open(tester, spot: const BoardPlace.output(1));
        await write(tester, 'Booth');
        Navigator.pop(tester.element(find.byType(CompanionDialog)));
        await tester.pumpAndSettle();

        expect(console.sent, const [
          RenameSpot(spot: 'output:1', name: 'Booth'),
        ]);
      });

      testWidgets('stays when nothing is written', (tester) async {
        await open(tester, spot: const BoardPlace.track(0));
        await write(tester, ' ');
        await tester.tap(find.text('Track 1').last);
        await tester.pumpAndSettle();

        expect(nameIn(tester), 'Track 1');
        expect(console.sent, isEmpty);
      });

      testWidgets('is the one of the console again when that refuses', (
        tester,
      ) async {
        console.answer = (_) =>
            const CommandAnswer.failed(CommandReason.notSaved);
        await open(tester);
        await write(tester, 'Ana');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();

        expect(nameIn(tester), 'Vocal mic');
      });

      testWidgets('follows the console, but not under the fingers', (
        tester,
      ) async {
        await open(tester);
        console.input(0, name: 'Mic A');
        await tester.pumpAndSettle();
        expect(nameIn(tester), 'Mic A');

        await write(tester, 'An');
        console.input(0, name: 'Mic B');
        await tester.pumpAndSettle();
        expect(nameIn(tester), 'An');
      });

      testWidgets('that nobody wrote is not sent, whatever the console says '
          'meanwhile', (tester) async {
        await open(tester);
        await tester.tap(inDialog(find.byType(TextField)));
        await tester.pump();
        console.input(0, name: 'Mic B');
        await tester.pumpAndSettle();

        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();

        expect(nameIn(tester), 'Mic B');
        expect(console.sent, isEmpty);
      });

      testWidgets('has 18 characters, or as many as it has', (tester) async {
        await open(tester);
        await write(tester, 'A name that is far too long');
        expect(nameIn(tester), 'A name that is far');

        await tester.testTextInput.receiveAction(TextInputAction.done);
        console.input(0, name: 'The mic beside the drums');
        await tester.pumpAndSettle();
        await write(tester, 'the mic beside the drums');
        expect(nameIn(tester), 'the mic beside the drums');
      });
    });

    group('what is plugged in', () {
      testWidgets('is a name to choose', (tester) async {
        await open(tester);
        expect(isChosen(tester, l10n.morePluggedMic), isTrue);

        // The player's own name for the same stays.
        await tester.tap(choice(l10n.morePluggedMic));
        await tester.tap(choice(l10n.morePluggedKeys));
        await tester.pump();
        expect(console.sent, const [RenameSpot(spot: 'input:0', name: 'Keys')]);
      });

      testWidgets('stays chosen when the dialog closes before the console '
          'says it', (tester) async {
        await open(tester);
        await tester.tap(choice(l10n.morePluggedKeys));
        await tester.pump();
        expect(nameIn(tester), 'Keys');
        await tester.tap(find.bySemanticsLabel(l10n.close));
        await tester.pumpAndSettle();

        expect(find.byType(MoreDialog), findsNothing);
        expect(console.sent, const [RenameSpot(spot: 'input:0', name: 'Keys')]);
      });

      for (final (source, word) in [
        (InputSource.guitar, l10n.morePluggedGuitar),
        (InputSource.synth, l10n.morePluggedKeys),
        (InputSource.keys, l10n.morePluggedKeys),
        (InputSource.drum, l10n.morePluggedDrums),
        (InputSource.pads, l10n.morePluggedDrums),
        (InputSource.unknown, l10n.morePluggedOther),
      ]) {
        testWidgets('is $word for ${source.name}', (tester) async {
          console.input(0, name: 'It', source: source);
          await open(tester);
          expect(isChosen(tester, word), isTrue);
        });
      }

      testWidgets('is for the player to write when it is something else', (
        tester,
      ) async {
        await open(tester);
        await tester.tap(choice(l10n.morePluggedOther));
        await tester.pumpAndSettle();

        final field = tester.widget<TextField>(
          inDialog(find.byType(TextField)),
        );
        expect(field.focusNode!.hasFocus, isTrue);
        expect(
          field.controller!.selection,
          const TextSelection(baseOffset: 0, extentOffset: 9),
        );
        expect(isChosen(tester, l10n.morePluggedOther), isTrue);

        // Without a name it is what it was.
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(isChosen(tester, l10n.morePluggedMic), isTrue);
        expect(console.sent, isEmpty);
      });

      testWidgets('is not asked of an instrument of the console', (
        tester,
      ) async {
        console.input(0, name: 'Drum kit', source: InputSource.instrument);
        await open(tester);
        expect(inDialog(find.text(l10n.morePlugged)), findsNothing);
      });
    });

    group('a track', () {
      const spot = BoardPlace.track(0);

      testWidgets('records from the inputs that are on', (tester) async {
        console.rigTrack(0, inputs: [1]);
        await open(tester, spot: spot);
        expect(isChosen(tester, 'Vocal mic'), isFalse);
        expect(isChosen(tester, 'Guitar'), isTrue);

        await tester.tap(choice('Vocal mic'));
        expect(console.edits, const [
          (
            to: SetInputRecords(input: 0, channel: 0, on: true),
            back: SetInputRecords(input: 0, channel: 0, on: false),
          ),
        ]);
      });

      testWidgets('fades for as long as the slider says', (tester) async {
        await open(tester, spot: spot);
        final slider = find.byType(LevelSlider);
        expect(inDialog(find.text('2 loops')), findsOneWidget);

        await tester.drag(slider, const Offset(900, 0));
        await tester.pumpAndSettle();
        final hold = console.holds.single;
        expect(hold.back, const SetFadeTime(channel: 0, time: 2));
        expect(hold.turned.last, const SetFadeTime(channel: 0, time: 8));
        expect(hold.released, isTrue);

        await tester.tap(choice(l10n.moreFadeInSeconds));
        expect(console.edits.single.to, const SetFadeUnit(FadeUnit.seconds));
        console.spotSettings(unit: FadeUnit.seconds, time: 4500);
        await tester.pumpAndSettle();
        expect(inDialog(find.text('4.5 s')), findsOneWidget);
      });

      testWidgets('turns around, unless it is empty', (tester) async {
        await open(tester, spot: spot);
        await tester.tap(choice(l10n.moreReverse));
        expect(
          console.edits.single.to,
          const SetTrackReversed(channel: 0, reversed: true),
        );

        await tester.tap(find.bySemanticsLabel(l10n.close));
        await tester.pumpAndSettle();
        await open(tester, spot: const BoardPlace.track(1));
        expect(
          tester.widget<CompanionTap>(choice(l10n.moreReverse)).onTap,
          isNull,
        );
      });

      testWidgets('has no choice of trails while its pedals differ', (
        tester,
      ) async {
        await open(tester, spot: spot);
        expect(isChosen(tester, l10n.moreTrailsOn), isFalse);
        expect(isChosen(tester, l10n.moreTrailsOff), isFalse);

        await tester.tap(choice(l10n.moreTrailsOff));
        await tester.tap(choice(l10n.moreTrailsOn));
        expect(console.sent, const [
          SetTrails(spot: 'track:0', on: false),
          SetTrails(spot: 'track:0', on: true),
        ]);
      });

      testWidgets('has its solo and its mute here on a phone only', (
        tester,
      ) async {
        await open(tester, spot: spot);
        expect(inDialog(find.text(l10n.soundsSolo)), findsNothing);
        await tester.tap(find.bySemanticsLabel(l10n.close));
        await tester.pumpAndSettle();

        await open(tester, spot: spot, size: _phone);
        await tester.tap(choice(l10n.soundsSolo));
        await tester.tap(choice(l10n.soundsMute));
        expect(
          console.edits.single.to,
          const SetTrackSolo(channel: 0, solo: true),
        );
        expect(console.muteSwitches, [0]);
      });
    });

    testWidgets('gives its place to the outputs on a phone', (tester) async {
      await open(tester, size: _phone);
      expect(inDialog(find.text(l10n.soundsMute)), findsNothing);

      await tester.tap(choice(l10n.outputsButton));
      await tester.pumpAndSettle();
      expect(find.byType(MoreDialog), findsNothing);
      expect(find.byType(OutputsTableDialog), findsOneWidget);
    });

    testWidgets('goes away with what it is about', (tester) async {
      await open(tester);
      console.plugIn([1]);
      await tester.pumpAndSettle();
      expect(find.byType(MoreDialog), findsNothing);
    });

    group('fits', () {
      setUpAll(loadScreenshotFonts);

      for (final (size, textScale) in const [
        (Size(1194, 834), 1.0),
        (Size(900, 700), 1.3),
        (Size(390, 844), 1.3),
        (Size(360, 640), 1.0),
      ]) {
        testWidgets('${size.width.toInt()} by ${size.height.toInt()} at a '
            'scale of $textScale, in Spanish', (tester) async {
          tester.platformDispatcher.textScaleFactorTestValue = textScale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          for (final spot in const [BoardPlace.input(0), BoardPlace.track(0)]) {
            await open(
              tester,
              spot: spot,
              size: size,
              locale: const Locale('es'),
            );
            expect(tester.takeException(), isNull);
            expect(
              clippedTexts(tester, within: find.byType(MoreDialog)).where(
                // What has scrolled away is whole all the same.
                (why) => !why.contains('past the clip'),
              ),
              isEmpty,
            );
            Navigator.pop(tester.element(find.byType(CompanionDialog)));
            await tester.pumpAndSettle();
          }
        });
      }
    });
  });

  test('a fade time is written as on the console', () {
    expect(
      [
        for (var step = 0; step < FadeUnit.loops.steps; step++)
          fadeText(l10n, FadeUnit.loops, FadeUnit.loops.at(step)),
        fadeText(l10n, FadeUnit.seconds, 500),
        fadeText(l10n, FadeUnit.seconds, 30000),
      ],
      [
        '¼ loop',
        '½ loop',
        '1 loop',
        '2 loops',
        '4 loops',
        '8 loops',
        '0.5 s',
        '30.0 s',
      ],
    );
  });
}
