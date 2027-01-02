import 'package:companion/common/small_pedals.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/board/pedal_picture.dart';
import 'package:companion/pedals/dialogs/add_pedal_dialog.dart';
import 'package:companion/pedals/dialogs/knobs_dialog.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/dialogs/pick_sound_dialog.dart';
import 'package:companion/sounds/view/sounds_page.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';
import '../pump_sounds.dart';
import '../sounds_console.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  late SoundsConsole console;

  Future<void> open(
    WidgetTester tester,
    Finder button, {
    Size size = const Size(1194, 834),
  }) async {
    await tester.pumpSounds(console, size: size);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  Finder within(Type dialog, Finder what) =>
      find.descendant(of: find.byType(dialog), matching: what);

  Finder knob(String label) => find.byWidgetPredicate(
    (widget) => widget is CompanionKnob && widget.label == label,
  );

  Finder tile(String name) => find.ancestor(
    of: within(PickSoundDialog, find.text(name)),
    matching: find.byType(CompanionTap),
  );

  bool isChosen(WidgetTester tester, String name) =>
      tester.widget<CompanionTap>(tile(name).first).selected!;

  group(KnobsDialog, () {
    setUp(() => console = SoundsConsole());

    Finder every(String pedal) =>
        find.bySemanticsLabel(l10n.soundsEveryKnob(pedal));

    for (final size in const [Size(1194, 834), Size(390, 844)]) {
      testWidgets('builds only the controls in sight and near it at '
          '${size.width.toInt()}', (tester) async {
        console.harmonies();
        await open(tester, every('Harmonizer'), size: size);
        expect(knob('Control 0'), findsOneWidget);
        expect(
          find.byType(CompanionKnob).evaluate().length,
          lessThan(SoundsConsole.harmonizer.controls.length / 2 + 1),
        );
        expect(knob('Control 30'), findsNothing);

        // A finger beside the knobs scrolls and turns none.
        final beside =
            tester.getTopLeft(
              within(KnobsDialog, find.byType(CustomScrollView)),
            ) +
            const Offset(4, 300);
        for (
          var drags = 0;
          drags < 20 && knob('Control 30').evaluate().isEmpty;
          drags++
        ) {
          await tester.dragFrom(beside, const Offset(0, -250));
          await tester.pumpAndSettle();
        }
        expect(console.holds, isEmpty);
        expect(knob('Control 30'), findsOneWidget);
        expect(knob('Control 0'), findsNothing);
      });
    }

    testWidgets('rebuilds only the knob that turns', (tester) async {
      console.harmonies();
      await open(tester, every('Harmonizer'));
      final before = {
        for (final knob in tester.widgetList<CompanionKnob>(
          find.byType(CompanionKnob),
        ))
          knob.label: knob,
      };

      console.harmonies(first: .7);
      await tester.pump();
      await tester.pump();
      for (final MapEntry(key: label, value: was) in before.entries) {
        final now = tester.widget<CompanionKnob>(knob(label));
        expect(identical(now, was), label != 'Control 0', reason: label);
      }
      expect(tester.widget<CompanionKnob>(knob('Control 0')).value, .7);
    });

    testWidgets('turns a control, one step to take back', (tester) async {
      await open(tester, every('Reverb'));
      await tester.drag(knob('Decay'), const Offset(0, -40));

      final hold = console.holds.single;
      expect(
        hold.back,
        const SetKnob(chain: 'input:0', slot: 'r', index: 0, setting: .5),
      );
      expect((hold.turned.last as SetKnob).setting, greaterThan(.6));
      expect(hold.released, isTrue);
    });

    testWidgets('snaps to the choices of a control and prints the one it '
        'stands at, whatever the console last wrote', (tester) async {
      await open(tester, every('Delay'));
      // The console still writes '2.1 s'.
      expect(
        find.descendant(of: knob('Type'), matching: find.text('Digital')),
        findsOneWidget,
      );
      final drag = await tester.startGesture(tester.getCenter(knob('Type')));
      await drag.moveBy(const Offset(0, -10));
      await drag.moveBy(const Offset(0, -20));
      expect(console.holds.where((hold) => hold.turned.isNotEmpty), isEmpty);
      await drag.moveBy(const Offset(0, -60));
      await drag.up();
      expect(console.holds.single.turned, const [
        SetKnob(chain: 'input:0', slot: 'd', index: 0, setting: 1),
      ]);

      // The repository gives the finger's own value back at once.
      console.say(
        StateKeys.knobs('input:0'),
        const KnobsInfo({
          'd': PedalSettings(on: true, values: {0: KnobValue(1, '2.1 s')}),
        }),
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.descendant(of: knob('Type'), matching: find.text('Dub')),
        findsOneWidget,
      );
    });

    for (final size in const [
      Size(1194, 834),
      Size(844, 390),
      Size(390, 844),
    ]) {
      testWidgets('puts the pedal on a footswitch at '
          '${size.width.toInt()}x${size.height.toInt()}', (tester) async {
        console.footswitches();
        await open(tester, every('Reverb'), size: size);
        final fifth = within(
          KnobsDialog,
          find.widgetWithText(CompanionTap, '5'),
        );
        await tester.ensureVisible(fifth);
        await tester.pumpAndSettle();
        await tester.tap(fifth);

        expect(console.sent, const [
          SetFootswitch(chain: 'input:0', slot: 'r', to: 'console:4'),
        ]);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('switches the pedal with a tap on it, and stays', (
      tester,
    ) async {
      await open(tester, every('Reverb'));
      await tester.tap(within(KnobsDialog, find.byType(PedalSwitch)));
      expect(console.sent, const [
        SetPedalOn(chain: 'input:0', slot: 'r', on: false),
      ]);
      await tester.pumpAndSettle();
      expect(find.byType(KnobsDialog), findsOneWidget);
    });

    testWidgets('takes the pedal off, and only the dialog goes away', (
      tester,
    ) async {
      await open(tester, every('Reverb'));
      await tester.tap(find.text(l10n.soundsRemove));
      console.board('input:0', [
        const BoardRun(
          input: 0,
          chains: ['input:0'],
          pedals: [SoundsConsole.delay],
        ),
      ]);
      await tester.pumpAndSettle();

      expect(console.sent, const [RemovePedal(chain: 'input:0', slot: 'r')]);
      expect(find.byType(KnobsDialog), findsNothing);
      expect(find.byType(SoundsView), findsOneWidget);
    });

    testWidgets('goes away with a pedal that is taken off on the console', (
      tester,
    ) async {
      await open(tester, every('Reverb'));
      console.board('input:0', const [
        BoardRun(input: 0, chains: ['input:0'], pedals: []),
      ]);
      await tester.pumpAndSettle();
      expect(find.byType(KnobsDialog), findsNothing);
      expect(find.byType(SoundsView), findsOneWidget);
    });

    testWidgets('has the switch and no knob for a plugin', (tester) async {
      console
        ..board('input:0', const [
          BoardRun(chains: ['input:0'], pedals: [SoundsConsole.plugin]),
        ])
        ..knobs('input:0', on: {'p': true});
      await open(tester, every('Tape Machine'));
      expect(within(KnobsDialog, find.byType(PlainPedal)), findsOneWidget);
      expect(find.byType(CompanionKnob), findsNothing);
      expect(find.text(l10n.soundsRemove), findsOneWidget);
    });
  });

  group(AddPedalDialog, () {
    setUp(() => console = SoundsConsole()..shelf());

    testWidgets('has the pedals of the console by group, and a box with a name '
        'for one that this app cannot draw', (tester) async {
      await open(tester, find.bySemanticsLabel(l10n.soundsAddPedal));
      expect(within(AddPedalDialog, find.text('Drive')), findsOneWidget);
      expect(within(AddPedalDialog, find.byType(SmallPedal)), findsNWidgets(2));
      expect(
        within(AddPedalDialog, find.widgetWithText(PlainPedal, 'Prism')),
        findsOneWidget,
      );
    });

    testWidgets('puts the one that is tapped at the end, and goes away', (
      tester,
    ) async {
      await open(tester, find.bySemanticsLabel(l10n.soundsAddPedal));
      await tester.tap(find.bySemanticsLabel('Amp'));
      await tester.pumpAndSettle();
      expect(console.sent, const [
        AddPedal(chain: 'input:0', index: 2, look: 'Amp'),
      ]);
      expect(find.byType(AddPedalDialog), findsNothing);
    });

    testWidgets('goes away when another board opens under it', (tester) async {
      await open(tester, find.bySemanticsLabel(l10n.soundsAddPedal));
      tester
          .element(find.byType(SoundsView))
          .read<SoundsCubit>()
          .choose(const BoardPlace.track(1));
      await tester.pumpAndSettle();
      expect(find.byType(AddPedalDialog), findsNothing);
      expect(find.byType(SoundsView), findsOneWidget);
    });
  });

  group(PickSoundDialog, () {
    setUp(() => console = SoundsConsole()..shelf());

    final sound = find.byType(CompanionPill);

    testWidgets('opens on the family that suits the input', (tester) async {
      await open(tester, sound);
      expect(find.text(l10n.soundsPick('Vocal mic')), findsOneWidget);
      expect(isChosen(tester, 'Vocal'), isTrue);
      expect(tile('Long Reverb'), findsWidgets);
      expect(tile('Bass DI'), findsNothing);
    });

    testWidgets('loads the one that is tapped by its id and stays, also when '
        'another has the same name', (tester) async {
      await open(tester, sound);
      await tester.tap(tile('Double').first);
      await tester.tap(tile('Studio').first);
      await tester.pump();
      await tester.tap(tile('Double').first);
      await tester.tap(tile(l10n.soundsNone).first);

      expect(console.sent, const [
        LoadSound(spot: 'input:0', sound: 'vocal-double'),
        LoadSound(spot: 'input:0', sound: 'studio-double'),
        LoadSound(spot: 'input:0', sound: null),
      ]);
      expect(find.byType(PickSoundDialog), findsOneWidget);
    });

    testWidgets('marks the one that the board has, and stays on the family '
        'when it changes', (tester) async {
      await open(tester, sound);
      expect(isChosen(tester, 'Double'), isFalse);
      expect(isChosen(tester, l10n.soundsNone), isFalse);

      console.board(
        'input:0',
        const [
          BoardRun(chains: ['input:0'], pedals: [SoundsConsole.reverb]),
        ],
        sound: 'Double',
        soundId: 'vocal-double',
      );
      await tester.pump();
      await tester.pump();
      expect(isChosen(tester, 'Double'), isTrue);

      console.board('input:0', const [
        BoardRun(chains: ['input:0'], pedals: []),
      ]);
      await tester.pump();
      await tester.pump();
      expect(isChosen(tester, l10n.soundsNone), isTrue);

      console.board('input:0', const [
        BoardRun(chains: ['input:0'], pedals: [SoundsConsole.reverb]),
      ], soundId: 'studio-double');
      await tester.pump();
      await tester.pump();
      expect(isChosen(tester, 'Double'), isFalse);
      expect(isChosen(tester, 'Vocal'), isTrue);
    });

    testWidgets('has the sounds the player saved, until there are none', (
      tester,
    ) async {
      await open(tester, sound);
      await tester.tap(tile(l10n.soundsSaved).first);
      await tester.pump();
      expect(tile('My voice'), findsWidgets);

      console.shelf(
        ShelfInfo(
          groups: const [],
          families: SoundsConsole.shelfInfo.families,
          saved: const [],
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(tile(l10n.soundsSaved), findsNothing);
      expect(isChosen(tester, 'Guitar'), isTrue);
    });
  });

  group('At a text scale of 1.3 on a phone, in Spanish,', () {
    setUpAll(loadScreenshotFonts);
    setUp(
      () => console = SoundsConsole()
        ..shelf()
        ..footswitches(ctrl: true),
    );

    final spanish = lookupAppLocalizations(const Locale('es'));

    for (final (name, button, dialog) in [
      ('the knobs', spanish.soundsEveryKnob('Reverb'), KnobsDialog),
      ('the pedals', spanish.soundsAddPedal, AddPedalDialog),
      ('the sounds', spanish.soundsOwn, PickSoundDialog),
    ]) {
      testWidgets('$name cut no text and can be hit by a finger', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpSounds(
          console,
          size: const Size(390, 844),
          locale: const Locale('es'),
        );
        final opener = find.bySemanticsLabel(button);
        await tester.ensureVisible(opener);
        await tester.tap(opener);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          clippedTexts(
            tester,
            within: find.byType(dialog),
          ).where((why) => !why.contains('past the clip')),
          isEmpty,
        );
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        // The footswitches are drawn in one row, where a number is as high as a
        // finger but not as wide. Everything else is both.
        await expectLater(
          tester,
          meetsGuideline(
            const MinimumTapTargetGuideline(
              size: Size(24, 44),
              link: 'https://www.w3.org/TR/WCAG22/#target-size-minimum',
            ),
          ),
        );
        console.say(StateKeys.footswitches, const FootswitchesInfo([]));
        await tester.pumpAndSettle();
        await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
        handle.dispose();
      });
    }
  });
}
