import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/pedals/board/board_cables.dart';
import 'package:companion/pedals/board/board_speaker.dart';
import 'package:companion/pedals/board/pedal_picture.dart';
import 'package:companion/sounds/board/sound_board.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/view/level_line.dart';
import 'package:companion/sounds/view/sounds_page.dart';
import 'package:companion/sounds/view/sounds_strip.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_art/pedal_art.dart';

import '../../outputs/routing.dart';
import '../pump_sounds.dart';
import '../sounds_console.dart';

void main() {
  group(SoundsView, () {
    late SoundsConsole console;

    setUp(() => console = SoundsConsole());

    Future<void> open(
      WidgetTester tester, {
      Size size = const Size(1194, 700),
      Widget view = const SoundsView(),
    }) => tester.pumpSounds(console, size: size, view: view);

    Future<void> tapTile(WidgetTester tester, String name) =>
        tester.tapTile(name);

    Finder control(String label) => find.byWidgetPredicate(
      (widget) => widget is CompanionDrag && widget.label == label,
    );

    AppLocalizations l10nOf(WidgetTester tester) =>
        tester.element(find.byType(SoundsStrip)).l10n;

    double levelOf(WidgetTester tester, String name) =>
        (tester
                    .widget<CustomPaint>(
                      find.descendant(
                        of: find.descendant(
                          of: find.ancestor(
                            of: find.descendant(
                              of: find.byType(SoundsStrip),
                              matching: find.text(name),
                            ),
                            matching: find.byType(CompanionTap),
                          ),
                          matching: find.byType(LevelLine),
                        ),
                        matching: find.byType(CustomPaint),
                      ),
                    )
                    .painter!
                as LevelLinePainter)
            .level
            .value;

    group('the strip', () {
      testWidgets('opens the board of the one that is tapped', (tester) async {
        await open(tester);
        await tapTile(tester, 'Track 4');

        expect(console.shown.last, 'track:3');
        expect(find.text(l10nOf(tester).soundsLoop), findsOneWidget);
      });

      testWidgets('brings a tile in sight on a phone when it is chosen '
          'elsewhere', (tester) async {
        await open(tester, size: const Size(390, 700));
        final last = find.descendant(
          of: find.byType(SoundsStrip),
          matching: find.text('Track 7'),
        );
        expect(last, findsNothing);

        tester
            .element(find.byType(SoundBoard))
            .read<SoundsCubit>()
            .choose(const BoardPlace.track(6));
        await tester.pump();
        await tester.pump();
        // It scrolls once the tiles are drawn.
        await tester.pump();
        expect(last.hitTestable(), findsOneWidget);
      });

      testWidgets('shows how loud each is, and lets it sink', (tester) async {
        await open(tester);

        console.loud(const LiveLevels(tracks: [255], inputs: {1: 64}));
        await tester.pump();
        expect(levelOf(tester, 'Track 1'), 1);
        expect(levelOf(tester, 'Guitar'), closeTo(.5, .01));
        expect(levelOf(tester, 'Track 2'), 0);

        console.loud(const LiveLevels(tracks: [0], inputs: {}));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 100));
        expect(levelOf(tester, 'Track 1'), inExclusiveRange(.3, .8));
        await tester.pumpAndSettle();
        expect(levelOf(tester, 'Track 1'), 0);
      });

      testWidgets('shows how loud the next one is where an input was that '
          'goes', (tester) async {
        await open(tester);
        console.loud(const LiveLevels(tracks: [], inputs: {0: 255}));
        await tester.pump();

        console.plugIn([1]);
        await tester.pump();
        await tester.pumpAndSettle();
        expect(levelOf(tester, 'Guitar'), 0);
      });

      testWidgets('shows the loudest track on all tracks, and on an output '
          'only of those that play there', (tester) async {
        console
          ..sharedBoards()
          ..route(
            plays: {
              'track:0': [1],
              'track:1': [0, 1],
            },
          );
        await open(tester);
        console.loud(const LiveLevels(tracks: [255, 64], inputs: {}));
        await tester.pump();

        expect(levelOf(tester, 'All tracks'), 1);
        expect(levelOf(tester, 'Main'), closeTo(.5, .01));
        expect(levelOf(tester, 'Monitor'), 1);

        console.route(
          plays: {
            'track:0': [0],
            'track:1': [0],
          },
        );
        await tester.pump();
        await tester.pumpAndSettle();
        expect(levelOf(tester, 'Main'), 1);
        expect(levelOf(tester, 'Monitor'), 0);
      });

      testWidgets('scrolls on a tablet too when there are many outputs', (
        tester,
      ) async {
        console.say(
          StateKeys.sharedBoards,
          SharedBoardsInfo({
            'allTracks': const [],
            for (var id = 0; id < 16; id++) 'output:$id': const [],
          }),
        );
        for (var id = 0; id < 16; id++) {
          console.output(id);
        }
        console.route(outputs: manyOutputs(16));
        await open(tester);
        expect(tester.takeException(), isNull);
        final scroll = find.descendant(
          of: find.byType(SoundsStrip),
          matching: find.byType(ListView),
        );
        expect(scroll, findsOneWidget);
      });

      testWidgets('has no tile for a board that an older console does not '
          'open', (tester) async {
        console
          ..route()
          ..output(0);
        await open(tester);
        final tiles = find.descendant(
          of: find.byType(SoundsStrip),
          matching: find.byType(CompanionTap),
        );
        expect(tiles, findsNWidgets(2 + 8));
      });
    });

    group('an output', () {
      setUp(() => console.sharedBoards());

      testWidgets('has a level up to 0 dB and a mute, and is heard as stereo '
          'or mono', (tester) async {
        console.output(1, gain: .5);
        await open(tester);
        final l10n = l10nOf(tester);
        await tapTile(tester, 'Monitor');
        expect(find.text(l10n.soundsEverything), findsOneWidget);
        expect(find.text(l10n.soundsRecordsTo), findsNothing);
        expect(find.text(l10n.soundsSolo), findsNothing);

        await tester.drag(control('Monitor level'), const Offset(0, -400));
        expect(
          (console.holds.last.turned.last as SetOutputLevel).gain,
          closeTo(1, .001),
        );
        await tester.tap(find.text(l10n.soundsMute));
        await tester.tap(find.text(l10n.soundsMono));
        expect(console.edits.map((edit) => edit.to), const [
          SetOutputMute(output: 1, muted: true),
          SetOutputMono(output: 1, mono: true),
        ]);

        console.output(1, muted: true, mono: true);
        await tester.pump();
        await tester.pump();
        expect(find.text(l10n.trackMuted), findsOneWidget);
        expect(
          tester
              .widget<CompanionSegmented<bool>>(
                find.byType(CompanionSegmented<bool>),
              )
              .selected,
          isTrue,
        );
      });

      testWidgets('says how much plays there, and opens what does', (
        tester,
      ) async {
        console.route(
          plays: {
            'click': [1],
            'track:0': [0, 1],
          },
        );
        await open(tester);
        final l10n = l10nOf(tester);
        await tapTile(tester, 'Monitor');
        await tester.tap(
          find.bySemanticsLabel(l10n.outputsPlaysHereNow('Monitor', 2)),
        );
        await tester.pumpAndSettle();
        expect(find.byType(WhatPlaysDialog), findsOneWidget);
        expect(find.text(l10n.outputsPlays('Monitor')), findsOneWidget);
      });

      testWidgets('keeps its mute on a phone', (tester) async {
        await open(tester, size: const Size(390, 720));
        final l10n = l10nOf(tester);
        tester
            .element(find.byType(SoundBoard))
            .read<SoundsCubit>()
            .choose(const BoardPlace.output(0));
        await tester.pump();
        await tester.pump();
        expect(find.text(l10n.soundsMute), findsOneWidget);
      });
    });

    testWidgets(
      'all tracks say that each keeps its output, and have no level',
      (tester) async {
        console.sharedBoards();
        await open(tester);
        final l10n = l10nOf(tester);
        await tapTile(tester, l10n.soundsAllTracksTile);

        expect(find.text(l10n.soundsOwnOutputs), findsOneWidget);
        // The speaker is there, and does not turn.
        expect(find.byType(StillSpeaker), findsOneWidget);
        expect(find.byType(SpeakerLevel), findsNothing);
        expect(find.byType(SpeakerPan), findsNothing);
        expect(find.byType(PlaysInButton), findsNothing);
        expect(find.text(l10n.soundsMute), findsNothing);
      },
    );

    group('the board', () {
      testWidgets('moves with the loop of a track that is heard, and with no '
          'input', (tester) async {
        console.clock
          ..loops[3] = const LoopAnchor(
            at: 0,
            position: .25,
            lapMicros: 1000000,
          )
          ..pictures[3] = Uint8List(8);
        await open(tester);
        List<LoopSound?> sounds() => [
          for (final life in tester.widgetList<SliderLife>(
            find.descendant(
              of: find.byType(SoundBoard),
              matching: find.byType(SliderLife),
            ),
          ))
            life.loop,
        ];
        expect(sounds(), isNotEmpty);
        expect(sounds(), everyElement(isNull));

        await tapTile(tester, 'Track 4');
        expect(sounds(), isNotEmpty);
        for (final sound in sounds()) {
          expect((sound!.isPlaying, sound.position()), (true, .25));
        }

        console.clock
          ..loops.clear()
          ..tell();
        await tester.pump();
        await tester.pump();
        expect(sounds(), everyElement(isNull));
      });

      testWidgets('has the pedals of the input between it and the speaker', (
        tester,
      ) async {
        await open(tester);

        final pedals = find.descendant(
          of: find.byType(SoundBoard),
          matching: find.byType(FxStompPedal),
        );
        expect(pedals, findsNWidgets(2));
        final [reverb, delay] = [
          tester.getCenter(pedals.first).dx,
          tester.getCenter(pedals.last).dx,
        ];
        expect(reverb, lessThan(delay));
        expect(
          delay,
          lessThan(tester.getCenter(control('Vocal mic level')).dx),
        );
        expect(console.shown.last, 'input:0');
      });

      testWidgets('shows a plugin as a box with its name, and no knob', (
        tester,
      ) async {
        console
          ..board('track:0', [
            const BoardRun(
              chains: ['loop:0:0', 'track:0'],
              pedals: [SoundsConsole.plugin],
            ),
          ])
          ..knobs('track:0', on: {'p': true});
        await open(tester);
        await tapTile(tester, 'Track 1');

        final box = find.byType(PedalSwitch);
        expect(
          find.descendant(of: box, matching: find.text('Tape Machine')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: box, matching: find.byType(FxStompPedal)),
          findsNothing,
        );
        expect(find.byType(LevelSlider), findsNothing);

        await tester.tap(box);
        expect(console.sent, const [
          SetPedalOn(chain: 'track:0', slot: 'p', on: false),
        ]);
      });

      testWidgets('shows the cable of one input of a track with two, and says '
          'where the other joins it', (tester) async {
        console.twoCables();
        await open(tester);
        await tapTile(tester, 'Track 1');

        final picker = find.byType(CompanionSegmented<int>);
        expect(find.text('Guitar joins before Tape Machine'), findsOneWidget);
        expect(control('Mix of Reverb'), findsOneWidget);
        expect(control('Type of Delay'), findsNothing);

        await tester.tap(
          find.descendant(of: picker, matching: find.text('Guitar')),
        );
        await tester.pump();
        expect(
          find.text('Vocal mic joins before Tape Machine'),
          findsOneWidget,
        );
        expect(control('Mix of Reverb'), findsNothing);
        expect(control('Type of Delay'), findsOneWidget);
      });

      testWidgets('still leads to the cable of an input that is gone', (
        tester,
      ) async {
        console
          ..twoCables()
          ..plugIn([0]);
        await open(tester);
        await tapTile(tester, 'Track 1');
        expect(control('Type of Delay'), findsNothing);

        final picker = find.byType(CompanionSegmented<int>);
        await tester.tap(find.descendant(of: picker, matching: find.text('2')));
        await tester.pump();
        expect(control('Type of Delay'), findsOneWidget);
        expect(picker, findsOneWidget);
      });

      testWidgets('says that an input is not heard live', (tester) async {
        await open(tester);
        final l10n = l10nOf(tester);
        expect(find.text(l10n.soundsNotHeard('Vocal mic')), findsNothing);

        console.input(0, name: 'Vocal mic', heard: InputHeard.off);
        await tester.pump();
        await tester.pump();
        expect(find.text(l10n.soundsNotHeard('Vocal mic')), findsOneWidget);

        console.input(0, name: 'Vocal mic', heard: InputHeard.auto);
        await tester.pump();
        await tester.pump();
        expect(
          find.text(l10n.soundsHeardWhileRecording('Vocal mic')),
          findsOneWidget,
        );
      });

      testWidgets('has the buttons for dialogs only when there is something '
          'to open', (tester) async {
        await open(tester);
        final l10n = l10nOf(tester);
        expect(find.bySemanticsLabel(l10n.soundsAddPedal), findsNothing);
        await tester.tap(find.text(l10n.soundsOwn));
        await tester.pump();
        expect(find.byType(CompanionDialog), findsNothing);

        final asked = <Object>[];
        await open(
          tester,
          view: SoundBoard(
            onAdd: () => asked.add('add'),
            onAllKnobs: asked.add,
          ),
        );
        await tester.tap(find.bySemanticsLabel(l10n.soundsAddPedal));
        await tester.tap(find.bySemanticsLabel(l10n.soundsEveryKnob('Delay')));
        expect(asked, ['add', SoundsConsole.delay]);
      });

      testWidgets('runs a light along the cables while the music plays, but '
          'not with reduced motion', (tester) async {
        await open(tester);
        expect(tester.binding.transientCallbackCount, 0);

        console.transport();
        await tester.pump();
        await tester.pump();
        expect(
          tester.widget<BoardCables>(find.byType(BoardCables)).isRunning,
          isTrue,
        );
        expect(tester.binding.transientCallbackCount, 1);

        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        await tester.pump();
        await tester.pump();
        expect(tester.binding.transientCallbackCount, 0);
      });
    });

    group('a finger', () {
      testWidgets('turns the main knob of a pedal, one step to take back', (
        tester,
      ) async {
        await open(tester);
        await tester.drag(control('Mix of Reverb'), const Offset(40, 0));

        final hold = console.holds.single;
        expect(
          hold.back,
          const SetKnob(chain: 'input:0', slot: 'r', index: 4, setting: .25),
        );
        expect((hold.turned.last as SetKnob).setting, greaterThan(.3));
        expect(hold.released, isTrue);
      });

      testWidgets('stops at the choices of a control that has them', (
        tester,
      ) async {
        await open(tester);
        // Halfway is the second of three.
        expect(
          find.descendant(
            of: control('Type of Delay'),
            matching: find.text('Digital'),
          ),
          findsOneWidget,
        );
        await tester.drag(control('Type of Delay'), const Offset(100, 0));
        expect((console.holds.single.turned.last as SetKnob).setting, 1);
      });

      testWidgets('redraws only the part of the speaker that turns', (
        tester,
      ) async {
        await open(tester);
        SpeakerPan pan() => tester.widget(find.byType(SpeakerPan));
        SpeakerLevel level() => tester.widget(find.byType(SpeakerLevel));
        final (beforePan, beforeLevel) = (pan(), level());
        console.input(0, name: 'Vocal mic', gain: .7);
        await tester.pump();
        await tester.pump();
        expect(level().gain, .7);
        expect(level(), isNot(same(beforeLevel)));
        expect(pan(), same(beforePan));
      });

      testWidgets('turns the speaker finer far beside it', (tester) async {
        await open(tester);
        double gain() => (console.holds.last.turned.last as SetInputLevel).gain;
        final finger = await tester.startGesture(
          tester.getCenter(control('Vocal mic level')),
        );
        await finger.moveBy(const Offset(0, 5));
        await finger.moveBy(const Offset(0, 10));
        final before = gain();
        await finger.moveBy(const Offset(0, 10));
        await finger.moveBy(const Offset(-200, 0));
        await finger.moveBy(const Offset(0, -10));
        await finger.up();

        // The way back up is not as far as the way down was.
        expect(gain(), lessThan(before - .001));
      });

      testWidgets('turns the speaker up to 0 dB for an input and past it for '
          'a track', (tester) async {
        await open(tester);
        await tester.drag(
          control('Vocal mic level'),
          const Offset(0, -400),
          warnIfMissed: false,
        );
        expect(
          (console.holds.last.turned.last as SetInputLevel).gain,
          closeTo(1, .001),
        );

        await tapTile(tester, 'Track 1');
        await tester.drag(control('Track 1 level'), const Offset(0, -400));
        expect(
          (console.holds.last.turned.last as SetTrackLevel).gain,
          closeTo(2, .01),
        );
      });

      testWidgets('moves the pan', (tester) async {
        await open(tester);
        await tester.drag(control('Vocal mic pan'), const Offset(-300, 0));
        expect(
          console.holds.single.turned.last,
          const SetInputPan(input: 0, pan: -1),
        );
      });
    });

    group('a tap', () {
      testWidgets('on a track number lets the input record there', (
        tester,
      ) async {
        await open(tester);
        final l10n = l10nOf(tester);
        final third = find.bySemanticsLabel(
          l10n.soundsRecordsToTrack('Track 3'),
        );
        expect(
          tester.getSemantics(third),
          isSemantics(isButton: true, isToggled: true),
        );
        await tester.tap(third);
        await tester.tap(
          find.bySemanticsLabel(l10n.soundsRecordsToTrack('Track 1')),
        );

        expect(console.edits.map((edit) => edit.to), const [
          SetInputRecords(input: 0, channel: 2, on: false),
          SetInputRecords(input: 0, channel: 0, on: true),
        ]);
      });

      testWidgets('mutes an input', (tester) async {
        console.listen(solo: {0});
        await open(tester);
        final l10n = l10nOf(tester);
        await tester.tap(find.text(l10n.soundsMute));
        expect(
          console.edits.single.to,
          const SetInputMute(input: 0, muted: true),
        );

        console.input(0, name: 'Vocal mic', muted: true);
        await tester.pump();
        await tester.pump();
        expect(find.text(l10n.trackMuted), findsOneWidget);
        expect(find.text(l10n.soundsSolo), findsNothing);
      });

      testWidgets('mutes a track, or lets it play alone, on a tablet', (
        tester,
      ) async {
        console.listen();
        await open(tester);
        final l10n = l10nOf(tester);
        await tapTile(tester, 'Track 1');
        expect(find.text(l10n.soundsRecordsTo), findsNothing);

        await tester.tap(find.text(l10n.soundsSolo));
        await tester.tap(find.text(l10n.soundsMute));
        expect(
          console.edits.single.to,
          const SetTrackSolo(channel: 0, solo: true),
        );
        expect(console.muteSwitches, [0]);

        console
          ..listen(solo: {0})
          ..rigTrack(0, muted: true);
        await tester.pump();
        await tester.pump();
        CompanionButton button(String label) =>
            tester.widget(find.widgetWithText(CompanionButton, label));
        expect(button(l10n.soundsSolo).on, isTrue);
        expect(button(l10n.trackMuted).on, isTrue);
      });

      testWidgets('cannot mute a track that is empty or records', (
        tester,
      ) async {
        console.rigTrack(0, state: TrackState.recording);
        await open(tester);
        await tapTile(tester, 'Track 1');

        expect(
          tester
              .widget<CompanionButton>(
                find.widgetWithText(CompanionButton, l10nOf(tester).soundsMute),
              )
              .onPressed,
          isNull,
        );
      });

      testWidgets('tells a screen reader which tracks a solo silences', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        console
          ..rigTrack(3, muted: true)
          ..listen(solo: {0});
        await open(tester);
        final l10n = l10nOf(tester);

        for (final label in [
          'Track 1',
          'Track 2, ${l10n.soundsSilencedBySolo}',
          'Track 4, ${l10n.trackMuted}',
        ]) {
          expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
        }
        handle.dispose();
      });

      testWidgets('leaves the mute and the solo of a track out on a phone', (
        tester,
      ) async {
        console.listen();
        await open(tester, size: const Size(390, 720));
        final l10n = l10nOf(tester);
        expect(find.text(l10n.soundsMute), findsOneWidget);
        await tapTile(tester, 'Track 1');

        expect(find.text(l10n.soundsMute), findsNothing);
        expect(find.text(l10n.soundsSolo), findsNothing);
      });

      testWidgets('switches the effects, and the button says that they are '
          'off', (tester) async {
        await open(tester);
        final l10n = l10nOf(tester);
        await tester.tap(find.text(l10n.soundsEffectsOff));
        console.knobs('input:0', on: {'r': false, 'd': false});
        await tester.pump();
        await tester.pump();
        await tester.tap(find.text(l10n.soundsEffectsAreOff));

        expect(console.sent, const [
          SetEffectsOn(spot: 'input:0', on: false),
          SetEffectsOn(spot: 'input:0', on: true),
        ]);
      });
    });

    group('the name of the sound', () {
      testWidgets('is that of the ready one, or asks for one', (tester) async {
        console
          ..board('track:0', [], sound: 'Warm Keys')
          ..board('track:1', const [BoardRun(chains: [], pedals: [])]);
        await open(tester);
        final l10n = l10nOf(tester);
        expect(find.text(l10n.soundsOwn), findsOneWidget);
        await tapTile(tester, 'Track 1');
        expect(find.text('Warm Keys'), findsOneWidget);
        await tapTile(tester, 'Track 2');
        expect(find.text(l10n.soundsChoose), findsOneWidget);
      });
    });

    group('for a screen reader', () {
      testWidgets('has a name, a value and two steps on each control', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        await open(tester);

        for (final label in [
          'Vocal mic level',
          'Vocal mic pan',
          'Mix of Reverb',
          'Type of Delay',
        ]) {
          final data = tester.getSemantics(control(label)).getSemanticsData();
          expect(data.label, label);
          expect(data.value, isNotEmpty);
          expect(data.hasAction(SemanticsAction.increase), isTrue);
          expect(data.hasAction(SemanticsAction.decrease), isTrue);
        }
        expect(
          tester.getSemantics(find.bySemanticsLabel('Reverb')),
          isSemantics(label: 'Reverb', isButton: true, isToggled: true),
        );
        handle.dispose();
      });

      testWidgets('has targets a finger can hit', (tester) async {
        final handle = tester.ensureSemantics();
        await open(tester, size: const Size(390, 720));
        await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        handle.dispose();
      });
    });
  });
}
