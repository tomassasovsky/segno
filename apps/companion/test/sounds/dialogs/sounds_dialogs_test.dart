import 'dart:async';

import 'package:companion/common/name_text.dart';
import 'package:companion/common/small_pedals.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/board/pedal_picture.dart';
import 'package:companion/pedals/dialogs/knobs_dialog.dart';
import 'package:companion/pedals/dialogs/pedal_shelf_dialog.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/dialogs/copy_pedal_dialog.dart';
import 'package:companion/sounds/dialogs/pick_sound_dialog.dart';
import 'package:companion/sounds/dialogs/saved_sounds.dart';
import 'package:companion/sounds/view/sounds_page.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';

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

    group('moves the pedal', () {
      Finder move(String label) => find.bySemanticsLabel(label);

      testWidgets('one place at a time, and not past an end', (tester) async {
        final handle = tester.ensureSemantics();
        await open(tester, every('Reverb'));
        final earlier = move(l10n.soundsMoveEarlier);
        final later = move(l10n.soundsMoveLater);
        expect(tester.getSemantics(earlier), isSemantics(isEnabled: false));
        // The place it is in now shows at once.
        final answer = Completer<CommandAnswer>();
        when(() => console.send(any())).thenAnswer((call) {
          console.sent.add(call.positionalArguments.single as Command);
          return answer.future;
        });
        await tester.tap(later);
        await tester.pump();

        expect(console.sent, const [
          MovePedal(chain: 'input:0', slot: 'r', to: 'input:0', index: 1),
        ]);
        expect(tester.getSemantics(earlier), isSemantics(isEnabled: true));
        expect(tester.getSemantics(later), isSemantics(isEnabled: false));

        await tester.tap(earlier);
        expect(
          console.sent.last,
          const MovePedal(chain: 'input:0', slot: 'r', to: 'input:0', index: 0),
        );
        handle.dispose();
      });
    });

    testWidgets('swaps the pedal, and has the knobs of the one that took its '
        'place', (tester) async {
      console
        ..shelf()
        ..footswitches();
      await open(tester, every('Reverb'));
      await tester.tap(find.text(l10n.soundsSwap));
      await tester.pump();
      expect(find.text(l10n.soundsSwapPedal('Reverb')), findsOneWidget);
      expect(find.byType(KnobsDialog), findsNothing);

      const swap = SwapPedal(chain: 'input:0', slot: 'r', look: 'Amp');
      console.answer = (_) => const CommandAnswer.ok(undo: '1');
      await tester.tap(find.bySemanticsLabel('Amp'));
      await tester.pumpAndSettle();
      expect(console.sent, const [swap]);

      // The dialog is on the knobs again when the board comes.
      console
        ..board('input:0', const [
          BoardRun(
            input: 0,
            chains: ['input:0'],
            pedals: [
              PedalInfo(
                slot: 'a',
                chain: 'input:0',
                look: 'Amp',
                name: 'Amp',
                plugin: false,
                controls: [
                  PedalControl(index: 0, label: 'Gain', rest: .3, face: true),
                ],
              ),
              SoundsConsole.delay,
            ],
          ),
        ])
        ..knobs('input:0', on: {'a': true, 'd': false});
      await tester.pumpAndSettle();
      expect(within(KnobsDialog, find.text('Amp')), findsOneWidget);
      expect(knob('Gain'), findsOneWidget);
      await tester.drag(knob('Gain'), const Offset(0, -40));
      expect((console.holds.single.back as SetKnob).slot, 'a');

      final fifth = within(KnobsDialog, find.widgetWithText(CompanionTap, '5'));
      await tester.ensureVisible(fifth);
      await tester.pumpAndSettle();
      await tester.tap(fifth);
      expect(
        console.sent.last,
        const SetFootswitch(chain: 'input:0', slot: 'a', to: 'console:4'),
      );
    });

    testWidgets('has no other pedal to swap for before the console says them', (
      tester,
    ) async {
      await open(tester, every('Reverb'));
      await tester.tap(find.text(l10n.soundsSwap));
      await tester.pump();
      expect(find.byType(KnobsDialog), findsOneWidget);
    });

    testWidgets('copies the pedal to another board, says so, and takes it '
        'back', (tester) async {
      console
        ..sharedBoards()
        ..answer = (_) => const CommandAnswer.ok(undo: '1');
      await open(tester, every('Delay'));
      await tester.tap(find.text(l10n.soundsCopyTo));
      await tester.pump();
      expect(find.text(l10n.soundsCopyPedal('Delay')), findsOneWidget);
      expect(
        [
          for (final name in tester.widgetList<NameText>(
            within(CopyPedalDialog, find.byType(NameText)),
          ))
            name.name,
        ],
        [
          'Guitar',
          for (var track = 1; track <= 8; track++) 'Track $track',
          l10n.soundsAllTracks,
          'Main',
          'Monitor',
        ],
      );

      await tester.tap(within(CopyPedalDialog, find.text('Track 2')));
      await tester.pumpAndSettle();
      expect(console.sent, const [
        CopyPedal(chain: 'input:0', slot: 'd', to: 'track:1'),
      ]);
      expect(find.byType(CopyPedalDialog), findsNothing);
      expect(find.text(l10n.soundsCopied('Delay', 'Track 2')), findsOneWidget);

      await tester.tap(find.text(l10n.undo));
      await tester.pumpAndSettle();
      expect(console.undos, 1);
      expect(find.text(l10n.soundsCopied('Delay', 'Track 2')), findsNothing);
    });

    testWidgets('puts the pedal back to how it came, and stays', (
      tester,
    ) async {
      console.answer = (_) => const CommandAnswer.ok(undo: '1');
      await open(tester, every('Delay'));
      await tester.tap(find.text(l10n.soundsReset));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(console.sent, const [ResetPedal(chain: 'input:0', slot: 'd')]);
      expect(find.byType(KnobsDialog), findsOneWidget);
      expect(find.text(l10n.soundsWasReset), findsOneWidget);

      // Another change is what an undo would take back now.
      console.steps(2);
      await tester.pumpAndSettle();
      expect(find.text(l10n.soundsWasReset), findsNothing);
      await tester.tap(find.text(l10n.soundsReset));
      await tester.pumpAndSettle();
      expect(find.text(l10n.soundsWasReset), findsOneWidget);
    });

    testWidgets('has no way back from a change that the console cannot take '
        'back, and says nothing of one it did not do', (tester) async {
      await open(tester, every('Delay'));
      await tester.tap(find.text(l10n.soundsReset));
      await tester.pumpAndSettle();
      expect(find.text(l10n.soundsWasReset), findsOneWidget);
      expect(find.text(l10n.undo), findsNothing);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      console.answer = (_) => const CommandAnswer.refused(.sessionBusy);
      await tester.tap(find.text(l10n.soundsReset));
      await tester.pumpAndSettle();
      expect(find.text(l10n.soundsWasReset), findsNothing);
    });

    testWidgets('lets the time follow the beat, where the pedal has one', (
      tester,
    ) async {
      await open(tester, every('Delay'));
      expect(find.text(l10n.soundsTimeOnBeat), findsNothing);
      console.say(
        StateKeys.knobs('input:0'),
        const KnobsInfo({
          'd': PedalSettings(
            on: true,
            onBeat: false,
            values: {0: KnobValue(1, '2.1 s')},
          ),
        }),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(find.text(l10n.soundsTimeOnBeat));
      expect(console.sent, const [
        SetPedalOnBeat(chain: 'input:0', slot: 'd', onBeat: true),
      ]);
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
      // It does not say how it comes.
      expect(find.text(l10n.soundsReset), findsNothing);
    });
  });

  group(PedalShelfDialog, () {
    setUp(() => console = SoundsConsole()..shelf());

    testWidgets('has the pedals of the console by group, and a box with a name '
        'for one that this app cannot draw', (tester) async {
      await open(tester, find.bySemanticsLabel(l10n.soundsAddPedal));
      expect(within(PedalShelfDialog, find.text('Drive')), findsOneWidget);
      expect(
        within(PedalShelfDialog, find.byType(SmallPedal)),
        findsNWidgets(2),
      );
      expect(
        within(PedalShelfDialog, find.widgetWithText(PlainPedal, 'Prism')),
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
      expect(find.byType(PedalShelfDialog), findsNothing);
    });

    testWidgets('goes away when another board opens under it', (tester) async {
      await open(tester, find.bySemanticsLabel(l10n.soundsAddPedal));
      tester
          .element(find.byType(SoundsView))
          .read<SoundsCubit>()
          .choose(const BoardPlace.track(1));
      await tester.pumpAndSettle();
      expect(find.byType(PedalShelfDialog), findsNothing);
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

    group('has the sounds the player saved,', () {
      Finder button(String name) => find.widgetWithText(CompanionButton, name);

      void saved(List<SoundInfo> sounds) => console.shelf(
        ShelfInfo(
          groups: const [],
          families: SoundsConsole.shelfInfo.families,
          saved: sounds,
        ),
      );

      /// Has the board run the saved sound [id].
      void has(String? id, {String? name}) => console.board(
        'input:0',
        const [
          BoardRun(chains: ['input:0'], pedals: [SoundsConsole.reverb]),
        ],
        soundId: id,
        sound: name,
      );

      Future<void> name(WidgetTester tester, String name) async {
        await tester.enterText(find.byType(EditableText), name);
        await tester.tap(button(l10n.save));
        await tester.pumpAndSettle();
      }

      testWidgets('which a tap loads', (tester) async {
        await open(tester, sound);
        await tester.tap(button('My voice'));
        expect(console.sent, const [
          LoadSound(spot: 'input:0', sound: 'mine-1'),
        ]);
        expect(button(l10n.soundsRename), findsNothing);
        expect(button(l10n.soundsDelete), findsNothing);
      });

      testWidgets('and saves one more, named after the one it has', (
        tester,
      ) async {
        has('vocal-double', name: 'Double');
        await open(tester, sound);
        await tester.tap(button(l10n.soundsSave));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<EditableText>(find.byType(EditableText))
              .controller
              .text,
          'Double',
        );

        await name(tester, ' Lead voice ');

        expect(console.sent, const [
          SaveSound(spot: 'input:0', name: 'Lead voice'),
        ]);
        expect(find.byType(PickSoundDialog), findsNothing);
        expect(find.text(l10n.soundsSaved('Lead voice')), findsOneWidget);
        expect(find.text(l10n.undo), findsNothing);
      });

      testWidgets('and saves over one only after asking', (tester) async {
        await open(tester, sound);
        await tester.tap(button(l10n.soundsSave));
        await tester.pumpAndSettle();
        await name(tester, 'my voice');
        expect(find.text(l10n.soundsReplaceTitle('My voice')), findsOneWidget);
        await tester.tap(button(l10n.cancel));
        await tester.pumpAndSettle();
        expect(console.sent, isEmpty);

        await tester.tap(button(l10n.soundsSave));
        await tester.pumpAndSettle();
        await name(tester, 'my voice');
        await tester.tap(button(l10n.soundsReplace));
        await tester.pumpAndSettle();

        expect(console.sent, const [
          SaveSound(spot: 'input:0', name: 'my voice', replacing: 'mine-1'),
        ]);
        expect(find.text(l10n.soundsSaved('My voice')), findsOneWidget);
      });

      testWidgets('and keeps quiet about one that is not saved', (
        tester,
      ) async {
        console.answer = (_) => const CommandAnswer.failed(.notSaved);
        await open(tester, sound);
        await tester.tap(button(l10n.soundsSave));
        await tester.pumpAndSettle();
        await name(tester, 'Lead voice');
        expect(find.text(l10n.soundsSaved('Lead voice')), findsNothing);
      });

      testWidgets('and renames the one the board has', (tester) async {
        saved(const [
          SoundInfo(id: 'mine-1', name: 'My voice', looks: []),
          SoundInfo(id: 'mine-2', name: 'Big voice', looks: []),
        ]);
        has('mine-1', name: 'My voice');
        await open(tester, sound);
        await tester.tap(button(l10n.soundsRename));
        await tester.pumpAndSettle();
        // The same name in another case is its own.
        await name(tester, 'MY voice');
        expect(console.sent, const [
          RenameSound(spot: 'input:0', sound: 'mine-1', name: 'MY voice'),
        ]);
        expect(find.byType(PickSoundDialog), findsNothing);

        await tester.tap(sound);
        await tester.pumpAndSettle();
        await tester.tap(button(l10n.soundsRename));
        await tester.pumpAndSettle();
        await name(tester, 'Big voice');
        await tester.tap(button(l10n.soundsReplace));
        await tester.pumpAndSettle();
        expect(
          console.sent.last,
          const RenameSound(
            spot: 'input:0',
            sound: 'mine-1',
            name: 'Big voice',
            replacing: 'mine-2',
          ),
        );
      });

      testWidgets('and deletes the one the board has, with a way back', (
        tester,
      ) async {
        console.answer = (_) => const CommandAnswer.ok(undo: '1');
        has('mine-1', name: 'My voice');
        await open(tester, sound);
        await tester.tap(button(l10n.soundsDelete));
        await tester.pumpAndSettle();
        expect(console.sent, const [DeleteSound('mine-1')]);
        expect(find.byType(PickSoundDialog), findsOneWidget);
        expect(find.text(l10n.soundsDeleted('My voice')), findsOneWidget);

        await tester.tap(find.text(l10n.undo));
        await tester.pumpAndSettle();
        expect(console.undos, 1);
        expect(find.text(l10n.soundsDeleted('My voice')), findsNothing);
      });

      testWidgets('until there are none, and nothing to save without '
          'pedals', (tester) async {
        await open(tester, sound);
        saved(const []);
        console.board('input:0', const [
          BoardRun(chains: ['input:0'], pedals: []),
        ]);
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(button('My voice'), findsNothing);
        expect(button(l10n.soundsSave), findsNothing);
      });

      testWidgets('and saves what all inputs of a track share, when there is '
          'something', (tester) async {
        console.twoCables(shared: const []);
        await tester.pumpSounds(console, size: const Size(1194, 834));
        await tester.tapTile('Track 1');
        await tester.tap(sound);
        await tester.pumpAndSettle();
        expect(button(l10n.soundsSave), findsNothing);

        console.twoCables();
        await tester.pump();
        await tester.pump();
        expect(button(l10n.soundsSave), findsOneWidget);
      });

      group('with Rename and Delete', () {
        // The letters of the test font are too wide for one line.
        setUpAll(loadScreenshotFonts);

        testWidgets('at the end of the line they share', (tester) async {
          has('mine-1', name: 'My voice');
          await open(tester, sound);
          final row = tester.getRect(find.byType(SavedSounds));
          final voice = tester.getRect(button('My voice'));
          final rename = tester.getRect(button(l10n.soundsRename));
          final delete = tester.getRect(button(l10n.soundsDelete));
          expect(rename.top, voice.top);
          expect(delete.top, voice.top);
          expect(rename.left, greaterThan(voice.right + 8));
          expect(delete.left, moreOrLessEquals(rename.right + 8));
          expect(delete.right, moreOrLessEquals(row.right));
        });

        testWidgets('and Delete below when only Rename fits', (tester) async {
          saved(const [
            SoundInfo(id: 'mine-1', name: 'My vocal', looks: []),
            SoundInfo(id: 'mine-2', name: 'Warm room', looks: []),
          ]);
          has('mine-1', name: 'My vocal');
          await open(tester, sound, size: const Size(390, 844));
          final row = tester.getRect(find.byType(SavedSounds));
          final rename = tester.getRect(button(l10n.soundsRename));
          final delete = tester.getRect(button(l10n.soundsDelete));
          expect(rename.top, tester.getRect(button('Warm room')).top);
          expect(rename.right, moreOrLessEquals(row.right));
          expect(delete.top, greaterThan(rename.bottom));
          expect(delete.left, moreOrLessEquals(row.left));
        });
      });

      for (final size in const [Size(390, 844), Size(844, 390)]) {
        testWidgets('as many as there are, without hiding the ready ones at '
            '${size.width.toInt()}x${size.height.toInt()}', (tester) async {
          saved([
            for (var index = 0; index < 40; index++)
              SoundInfo(
                id: 'mine-$index',
                name: 'Sound $index',
                looks: const [],
              ),
          ]);
          await open(tester, sound, size: size);
          expect(tester.takeException(), isNull);
          expect(tile(l10n.soundsNone).hitTestable(), findsWidgets);
          await tester.ensureVisible(button('Sound 39'));
          await tester.pumpAndSettle();
          await tester.tap(button('Sound 39'));
          expect(console.sent, hasLength(1));
        });
      }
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
      ('the pedals', spanish.soundsAddPedal, PedalShelfDialog),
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
