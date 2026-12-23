import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/looper/view/sound/sound_page.dart';
import 'package:segno_engine/segno_engine.dart' as le;

import '../../../helpers/sound_harness.dart';
import '../../../helpers/text_fit.dart';

void main() {
  setUpAll(loadBundledFonts);

  Finder key(String name) => find.byKey(Key(name));
  Finder pedal(String id) => find.byKey(ValueKey(('board_pedal', id)));
  Finder tile(FxDestination of) =>
      find.byKey(ValueKey(('board_tile', ChainSpot(of) as SoundSpot)));
  Finder trackTile(int channel) => tile(FxDestination.recordedTrack(channel));

  /// The picture of a pedal, away from its switch.
  Offset faceOf(WidgetTester tester, String id) =>
      tester.getRect(soundPedalArt(id)).topCenter + const Offset(0, 60);

  /// Every text cut short. A tile scrolled out of sight is not.
  Iterable<String> cut(WidgetTester tester) =>
      clippedTexts(tester)
          .where((each) => !each.contains('reaches past the clip'));

  Future<void> tap(WidgetTester tester, Finder at) async {
    await tester.tap(at);
    await tester.pumpAndSettle();
  }

  group('what the page shows', () {
    // Made inside the test, whose clock its cubits' futures run on.
    void testSound(
      String name,
      Future<void> Function(WidgetTester tester, SoundHarness sound) body,
    ) => testWidgets(name, (tester) => body(tester, SoundHarness()));

    testSound('every input, track, player and output has a tile', (
      tester,
      sound,
    ) async {
      await sound.pump(tester, rig: soundBoardRig());
      for (final spot in [
        for (var i = 0; i < 3; i++) ChainSpot(FxDestination.liveInput(i)),
        for (var i = 0; i < 8; i++) ChainSpot(FxDestination.recordedTrack(i)),
        const ChainSpot(FxDestination.allTracks()),
        const PlayerSpot(SoundPlayer.backing),
        const PlayerSpot(SoundPlayer.click),
        for (var i = 0; i < 2; i++) ChainSpot(FxDestination.output(i)),
      ]) {
        expect(
          find.byKey(ValueKey(('board_tile', spot))),
          findsOneWidget,
          reason: '$spot',
        );
      }
    });

    testSound('it opens on the selected track, and a tile shows its board', (
      tester,
      sound,
    ) async {
      await sound.pump(tester, rig: soundPedalRig(), cursor: 0);
      expect(pedal('t0-0 0 Compressor'), findsOneWidget);
      await tap(tester, trackTile(2));
      expect(pedal('t0-0 0 Compressor'), findsNothing);
      expect(pedal('t2-1 0 Compressor'), findsOneWidget);
      expect(find.text('RC20'), findsOneWidget);
    });

    testSound('an input records into the tracks tapped, unless one records '
        'now', (tester, sound) async {
      await sound.pump(
        tester,
        rig: soundBoardRig(seventh: TrackState.recording),
        page: const SoundPage(initial: FxDestination.liveInput(1)),
      );
      await tap(tester, key('board_record_7'));
      verify(
        () => sound.bloc.add(
          const LooperRecordingInputChanged(7, 1, selected: true),
        ),
      ).called(1);
      await tester.tap(key('board_record_6'), warnIfMissed: false);
      verifyNever(
        () => sound.bloc.add(
          const LooperRecordingInputChanged(6, 1, selected: true),
        ),
      );
      await tap(tester, key('board_undo'));
      verify(
        () => sound.bloc.add(
          const LooperRecordingInputChanged(7, 1, selected: false),
        ),
      ).called(1);
    });

    testSound('the speaker lists the outputs, and its opener closes it', (
      tester,
      sound,
    ) async {
      await sound.pump(tester, rig: soundPedalRig(), cursor: 0);
      await tap(tester, key('board_outputs'));
      await tap(tester, key('board_output_1'));
      verify(() => sound.bloc.add(const LooperTrackOutputChanged(0, 0xF)))
          .called(1);
      expect(key('board_output_1').hitTestable(), findsOneWidget);
      await tap(tester, key('board_outputs'));
      expect(key('board_output_1').hitTestable(), findsNothing);
    });

    testSound('the encoder turns the level, and one undo takes the turn '
        'back', (tester, sound) async {
      await sound.pump(tester, rig: soundPedalRig(), cursor: 0);
      void turn(int by) => Actions.invoke(
        FocusManager.instance.primaryFocus!.context!,
        StageEncoderTurnIntent(by),
      );
      turn(2);
      verify(() => sound.bloc.add(const LooperVolumeChanged(0, 1.02)))
          .called(1);
      turn(1);
      verify(() => sound.bloc.add(const LooperVolumeChanged(0, 1.03)))
          .called(1);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      await tap(tester, key('board_undo'));
      verify(() => sound.bloc.add(const LooperVolumeChanged(0, 1))).called(1);
      expect(key('board_undo').hitTestable(), findsNothing);
    });

    testSound('Escape closes what is on top, one at a time', (
      tester,
      sound,
    ) async {
      await sound.pump(tester, rig: soundPedalRig(), cursor: 0);
      await tester.tapAt(faceOf(tester, 't0-0 0 Compressor'));
      await tester.pumpAndSettle();
      expect(key('board_swap').hitTestable(), findsOneWidget);
      await tap(tester, key('board_swap'));
      expect(key('board_shelf_close'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(key('board_shelf_close'), findsNothing);
      expect(key('board_swap').hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(key('board_swap'), findsNothing);
      expect(find.byType(SoundPage), findsOneWidget);
    });

    testSound('it falls back to a track when the output shown goes away', (
      tester,
      sound,
    ) async {
      await sound.pump(
        tester,
        rig: soundBoardRig(),
        page: const SoundPage(initial: FxDestination.output(1)),
      );
      final next = soundBoardRig(outputChannels: 2);
      when(() => sound.bloc.state).thenReturn(next);
      sound.changes.add(next);
      await tester.pumpAndSettle();
      expect(tile(const FxDestination.output(1)), findsNothing);
      expect(find.text('GUITAR'), findsOneWidget);
    });

    for (final locale in const [Locale('en'), Locale('es')]) {
      for (final large in [false, true]) {
        testSound('no words are cut (${locale.languageCode}'
            '${large ? ', Large' : ''})', (tester, sound) async {
          await sound.pump(
            tester,
            rig: soundPedalRig(),
            cursor: 0,
            locale: locale,
            largeText: large,
          );
          expect(cut(tester), isEmpty, reason: 'track 1');
          for (final spot in [
            trackTile(1),
            trackTile(2),
            trackTile(3),
            trackTile(4),
            tile(const FxDestination.liveInput(0)),
            tile(const FxDestination.allTracks()),
          ]) {
            await tap(tester, spot);
            expect(cut(tester), isEmpty, reason: '$spot');
          }
          await tap(tester, key('board_levels'));
          expect(cut(tester), isEmpty, reason: 'levels');
        });
      }
    }
  });

  group('what the player does', () {
    void testLive(
      String name,
      Future<void> Function(WidgetTester tester, LiveSound sound) body,
    ) => testWidgets(name, (tester) async {
      final sound = LiveSound();
      await sound.pump(
        tester,
        tracks: [
          (
            inputs: [
              (0, ['Compressor', 'Overdrive']),
            ],
            shared: ['Reverb'],
          ),
          (
            inputs: [
              (0, ['Overdrive']),
              (1, []),
            ],
            shared: ['Reverb'],
          ),
          (
            inputs: [
              (0, ['Overdrive']),
              for (var i = 1; i < 4; i++) (i, []),
            ],
            shared: ['Reverb'],
          ),
          (
            inputs: [
              (0, ['Compressor', 'Overdrive', 'Chorus', 'Delay']),
              (1, ['Overdrive', 'Chorus', 'Delay']),
            ],
            shared: ['Reverb'],
          ),
        ],
        catalogue: const FxCatalogue(
          families: [
            FxFamily(
              name: 'Guitar Rack',
              slug: 'guitar',
              presets: [
                FxPreset(
                  family: 'Guitar Rack',
                  name: 'Room',
                  id: 'room-1',
                  type: 1,
                  params: {'Compressor': 1, 'Delay': 1, 'Reverb': 1},
                ),
              ],
            ),
          ],
        ),
      );
      await body(tester, sound);
    });

    /// Picks the only ready-made sound for the track on show, and goes one
    /// frame on: the shelf is still closing.
    Future<void> pick(WidgetTester tester) async {
      await tap(tester, key('board_sound'));
      await tester.tap(find.byKey(const ValueKey(('board_sound', 'Room'))));
      await tester.pump();
    }

    Future<void> undo(WidgetTester tester, LiveSound sound) async {
      await tester.tap(key('board_undo'));
      await sound.settle(tester);
    }

    /// Holds pedal [id] until it lifts, carries it to [to] and lets go.
    Future<void> carry(
      WidgetTester tester,
      LiveSound sound,
      String id,
      Offset to,
    ) async {
      final finger = await tester.startGesture(faceOf(tester, id));
      await tester.pump(const Duration(milliseconds: 300));
      await finger.moveTo(to);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      await finger.up();
      await sound.settle(tester);
    }

    testLive('a tap on its switch turns a pedal off, and undo turns it on', (
      tester,
      sound,
    ) async {
      bool on() =>
          (sound.repository.laneEffects(0, 0).last as BuiltInEffect).enabled;
      final art = tester.getRect(soundPedalArt('t0-0 Overdrive'));
      await tester.tapAt(art.bottomCenter - const Offset(0, 40));
      await sound.settle(tester);
      expect(on(), isFalse);
      await undo(tester, sound);
      expect(on(), isTrue);
    });

    testWidgets('undo of an edit to another input leaves the close-up', (
      tester,
    ) async {
      final sound = LiveSound();
      await sound.pump(
        tester,
        tracks: [
          (
            inputs: [
              (0, ['Overdrive']),
              (1, ['Delay']),
              (2, []),
            ],
            shared: ['Reverb'],
          ),
        ],
      );
      final art = tester.getRect(soundPedalArt('t0-0 Overdrive'));
      await tester.tapAt(art.bottomCenter - const Offset(0, 20));
      await sound.settle(tester);
      await tap(tester, key('board_input_1'));
      await tester.tapAt(faceOf(tester, 't0-1 Delay'));
      await tester.pumpAndSettle();
      expect(key('board_swap').hitTestable(), findsOneWidget);
      await undo(tester, sound);
      expect(tester.takeException(), isNull);
      expect(key('board_swap').hitTestable(), findsNothing);
      expect(pedal('t0-0 Overdrive'), findsOneWidget);
    });

    testLive('Hear it live sets both inputs of a stereo pair, and one undo '
        'puts back what each had', (tester, sound) async {
      final repository = sound.repository;
      await sound.monitors.setMode(1, MonitorMode.auto);
      expect(repository.setInputPair(input: 0, paired: true), EngineResult.ok);
      await sound.settle(tester);
      // Linking alone changes nothing that is heard.
      expect(repository.monitorMode(0), MonitorMode.off);
      expect(repository.monitorMode(1), MonitorMode.auto);
      await tap(tester, tile(const FxDestination.liveInput(0)));
      await tap(tester, key('board_outputs'));
      await tester.tap(find.byKey(const ValueKey(MonitorMode.on)));
      await sound.settle(tester);
      for (final input in [0, 1]) {
        expect(repository.monitorMode(input), MonitorMode.on);
        expect(await sound.settings.loadMonitorInputMode(input), 'on');
      }
      expect(repository.monitorMode(2), MonitorMode.off);
      await undo(tester, sound);
      expect(repository.monitorMode(0), MonitorMode.off);
      expect(repository.monitorMode(1), MonitorMode.auto);
      expect(await sound.settings.loadMonitorInputMode(0), 'off');
      expect(await sound.settings.loadMonitorInputMode(1), 'auto');
    });

    testLive('a pedal switched off on a stereo pair is off for both inputs, '
        'and one undo puts both back (SEG-256)', (tester, sound) async {
      final repository = sound.repository
        ..setMonitorEffects(
          input: 0,
          effects: [soundPedal('i0 Overdrive', 'Overdrive')],
        )
        ..setMonitorEffects(
          input: 1,
          effects: [soundPedal('i1 Delay', 'Delay')],
        );
      final own = repository.monitorEffects(1);
      expect(repository.setInputPair(input: 0, paired: true), EngineResult.ok);
      await sound.settle(tester);
      List<(le.TrackEffectType, bool)> plays(int input) => [
        for (final (index, slot)
            in sound
                .engine
                .fxRecipes[(le.FxOwner.monitor, input, 0)]!
                .slots
                .indexed)
          (
            slot.type,
            sound.engine.monitorFxEnabled[(input, index)] ?? slot.enabled,
          ),
      ];
      await tap(tester, tile(const FxDestination.liveInput(0)));
      final art = tester.getRect(soundPedalArt('i0 Overdrive'));
      await tester.tapAt(art.bottomCenter - const Offset(0, 40));
      await sound.settle(tester);
      for (final input in [0, 1]) {
        expect(plays(input), [(le.TrackEffectType.overdrive, false)]);
      }
      sound.engine.monitorFxEnabled.clear();
      await undo(tester, sound);
      for (final input in [0, 1]) {
        expect(plays(input), [(le.TrackEffectType.overdrive, true)]);
      }
      expect(repository.monitorEffects(1), own);
    });

    testLive('an output chosen for a stereo pair is both inputs’, and one '
        'undo puts back what each had', (tester, sound) async {
      final repository = sound.repository;
      await sound.monitors.setOutputMask(1, 0x1);
      expect(repository.setInputPair(input: 0, paired: true), EngineResult.ok);
      await sound.settle(tester);
      await tap(tester, tile(const FxDestination.liveInput(0)));
      await tap(tester, key('board_outputs'));
      await tester.tap(key('board_output_1'));
      await sound.settle(tester);
      // It was never heard, so it plays through the one chosen alone.
      for (final input in [0, 1]) {
        expect(repository.monitorOutput(input), 0xC);
        expect(repository.monitorMode(input), MonitorMode.on);
      }
      expect(repository.monitorOutput(2), 0x3);
      await undo(tester, sound);
      expect(repository.monitorOutput(0), 0x3);
      expect(repository.monitorOutput(1), 0x1);
      for (final input in [0, 1]) {
        expect(repository.monitorMode(input), MonitorMode.off);
      }
    });

    testLive('an output taken from a stereo pair wakes neither', (
      tester,
      sound,
    ) async {
      final repository = sound.repository;
      await sound.monitors.setMode(0, MonitorMode.on);
      await sound.monitors.setOutputMask(0, 0xF);
      expect(repository.setInputPair(input: 0, paired: true), EngineResult.ok);
      await sound.settle(tester);
      await tap(tester, tile(const FxDestination.liveInput(0)));
      await tap(tester, key('board_outputs'));
      await tester.tap(key('board_output_1'));
      await sound.settle(tester);
      expect(repository.monitorOutput(0), 0x3);
      expect(repository.monitorOutput(1), 0x3);
      expect(repository.monitorMode(1), MonitorMode.off);
      await tester.tap(key('board_output_1'));
      await sound.settle(tester);
      expect(repository.monitorMode(1), MonitorMode.on);
    });

    testLive('a level turned on a stereo pair is both inputs’, and one undo '
        'puts back what each had', (tester, sound) async {
      final repository = sound.repository;
      await sound.monitors.setVolume(1, 0.2);
      expect(repository.setInputPair(input: 0, paired: true), EngineResult.ok);
      await sound.settle(tester);
      await tap(tester, tile(const FxDestination.liveInput(0)));
      await tester.drag(key('board_speaker'), const Offset(-100, 0));
      await sound.settle(tester);
      expect(repository.monitorVolume(0), inExclusiveRange(0.2, 1));
      expect(repository.monitorVolume(1), repository.monitorVolume(0));
      expect(repository.monitorVolume(2), 1);
      await undo(tester, sound);
      expect(repository.monitorVolume(0), 1);
      expect(repository.monitorVolume(1), 0.2);
    });

    for (final levels in [false, true]) {
      testLive('a double tap on ${levels ? 'the fader' : 'the speaker'} of a '
          'stereo pair resets both inputs, and one undo puts back what each '
          'had', (tester, sound) async {
        final repository = sound.repository;
        await sound.monitors.setVolume(1, 0.2);
        repository.setInputPair(input: 0, paired: true);
        await sound.settle(tester);
        final input = tile(const FxDestination.liveInput(0));
        if (levels) {
          await tap(tester, key('board_levels'));
        } else {
          await tap(tester, input);
        }
        final on = levels ? input : key('board_speaker');
        await tester.tap(on);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(on);
        await sound.settle(tester);
        expect(repository.monitorVolume(0), 1);
        expect(repository.monitorVolume(1), 1);
        await undo(tester, sound);
        expect(repository.monitorVolume(0), 1);
        expect(repository.monitorVolume(1), 0.2);
      });
    }

    testLive('undo of a level turned before linking leaves the other input', (
      tester,
      sound,
    ) async {
      final repository = sound.repository;
      await sound.monitors.setVolume(1, 0.2);
      await sound.settle(tester);
      await tap(tester, tile(const FxDestination.liveInput(0)));
      await tester.drag(key('board_speaker'), const Offset(-100, 0));
      await sound.settle(tester);
      repository.setInputPair(input: 0, paired: true);
      await sound.settle(tester);
      await undo(tester, sound);
      expect(repository.monitorVolume(0), 1);
      expect(repository.monitorVolume(1), 0.2);
    });

    testLive('a pedal goes where it is dropped, and undo puts it back', (
      tester,
      sound,
    ) async {
      final first = sound.own(0, 0);
      await carry(
        tester,
        sound,
        't0-0 Overdrive',
        faceOf(tester, 't0-0 Compressor') - const Offset(90, 0),
      );
      expect(sound.own(0, 0), first.reversed);
      await undo(tester, sound);
      expect(sound.own(0, 0), first);
    });

    testLive('dropped at the top it leaves the board', (tester, sound) async {
      await carry(tester, sound, 't0-0 Compressor', const Offset(960, 60));
      expect(sound.own(0, 0), ['overdrive']);
      expect(pedal('t0-0 Compressor'), findsNothing);
      await undo(tester, sound);
      expect(sound.own(0, 0), hasLength(2));
      expect(pedal('t0-0 Compressor'), findsOneWidget);
    });

    testLive('dropped on another track it is copied there', (
      tester,
      sound,
    ) async {
      final before = sound.shared(1);
      await carry(
        tester,
        sound,
        't0-0 Compressor',
        tester.getCenter(trackTile(1)),
      );
      expect(sound.own(0, 0), hasLength(2));
      expect(sound.shared(1), hasLength(before.length + 1));
      expect(pedal('t0-0 Compressor'), findsOneWidget);
    });

    testLive('dropped past the join, it is everyone’s; undo makes it the '
        'input’s again', (tester, sound) async {
      await tap(tester, trackTile(1));
      final after =
          tester.getRect(soundPedalArt('t1 Reverb')).centerRight +
          const Offset(60, 0);
      await carry(tester, sound, 't1-0 Overdrive', after);
      expect(sound.own(1, 0), isEmpty);
      expect(sound.shared(1), hasLength(2));
      await undo(tester, sound);
      expect(sound.own(1, 0), hasLength(1));
      expect(sound.shared(1), hasLength(1));
    });

    testLive('dropped on another input of the box it goes there, and that '
        'input opens', (tester, sound) async {
      await tap(tester, trackTile(2));
      await carry(
        tester,
        sound,
        't2-0 Overdrive',
        tester.getCenter(key('board_input_2')),
      );
      expect(sound.own(2, 0), isEmpty);
      expect(sound.own(2, 2), hasLength(1));
      expect(
        find.byWidgetPredicate(
          (widget) => switch (widget.key) {
            ValueKey(value: ('board_pedal', final String _)) => true,
            _ => false,
          },
        ),
        findsNWidgets(2),
      );
    });

    testLive('the shelf adds a pedal at the end, and undo takes it off', (
      tester,
      sound,
    ) async {
      await tap(tester, find.byKey(const ValueKey(('board_add', 0))));
      await tester.tap(find.byKey(const ValueKey(('board_pedal', 'Delay'))));
      await sound.settle(tester);
      expect(key('board_shelf_close'), findsNothing);
      expect(sound.shared(0), hasLength(2));
      await undo(tester, sound);
      expect(sound.shared(0), hasLength(1));
    });

    testLive('a sound just picked is of its own board, whatever is tapped '
        'next', (tester, sound) async {
      final before = sound.shared(0);
      final other = sound.shared(1);
      await pick(tester);
      expect(sound.shared(0), before);
      await tester.tap(trackTile(1));
      await sound.settle(tester);
      expect(sound.shared(0), isNot(before));
      expect(sound.shared(1), other);
      expect(pedal('t1 Reverb'), findsOneWidget);
      await undo(tester, sound);
      expect(sound.shared(0), before);
      expect(pedal('t0 Reverb'), findsOneWidget);
    });

    testLive('a sound just picked stays when the page goes', (
      tester,
      sound,
    ) async {
      final before = sound.shared(0);
      await pick(tester);
      await tester.pumpWidget(const SizedBox());
      await sound.settle(tester);
      expect(sound.shared(0), isNot(before));
    });

    testLive('an undo that puts the inputs back in their box leaves a pedal '
        'seen close up that is not on show there', (tester, sound) async {
      await tap(tester, trackTile(3));
      await carry(tester, sound, 't3-0 Compressor', const Offset(960, 60));
      await tester.tapAt(faceOf(tester, 't3-1 Overdrive'));
      await tester.pumpAndSettle();
      expect(key('board_swap').hitTestable(), findsOneWidget);
      await undo(tester, sound);
      expect(tester.takeException(), isNull);
      expect(pedal('t3-0 Compressor'), findsOneWidget);
      expect(key('board_swap'), findsNothing);
    });

    for (final (at, name) in [(0, 'Compressor'), (3, 'Delay')]) {
      testLive('Reset puts all of a $name back to how it comes, and one undo '
          'brings it all back', (tester, sound) async {
        BuiltInEffect now() =>
            sound.repository.laneEffects(3, 0)[at] as BuiltInEffect;
        final comes = now().params;
        for (var i = 0; i < comes.length; i++) {
          sound.repository.setLaneEffectParam(
            channel: 3,
            lane: 0,
            index: at,
            param: i,
            value: comes[i] > 0.5 ? 0 : 1,
          );
        }
        await tap(tester, trackTile(3));
        await sound.settle(tester);
        final changed = now().params;
        await tester.tapAt(faceOf(tester, 't3-0 $name'));
        await sound.settle(tester);
        await tester.tap(key('board_reset'));
        await sound.settle(tester);
        final reset = now().params;
        for (final param in fxEntryControls(now()).params) {
          expect(
            reset[param],
            moreOrLessEquals(comes[param], epsilon: 0.001),
            reason: '$param',
          );
        }
        expect(reset, isNot(changed));
        await undo(tester, sound);
        expect(now().params, changed);
      });
    }

    testLive('Reset on a pedal as it comes leaves nothing to undo', (
      tester,
      sound,
    ) async {
      await tester.tapAt(faceOf(tester, 't0-0 Compressor'));
      await sound.settle(tester);
      await tester.tap(key('board_reset'));
      await sound.settle(tester);
      expect(key('board_undo').hitTestable(), findsNothing);
    });

    testLive('a knob held as another pedal is opened turns its own pedal '
        'only', (tester, sound) async {
      List<double> params(int i) =>
          (sound.repository.laneEffects(0, 0)[i] as BuiltInEffect).params;
      final (first, second) = (params(0), params(1));
      await tester.tapAt(faceOf(tester, 't0-0 Compressor'));
      await tester.pumpAndSettle();
      final finger = await tester.startGesture(
        tester.getCenter(key('board_control_0')),
        pointer: 5,
      );
      await finger.moveBy(const Offset(40, 0));
      await finger.moveBy(const Offset(40, 0));
      await sound.settle(tester);
      expect(params(0), isNot(first));
      await tester.tap(
        find.byKey(const ValueKey(('board_thumb', 't0-0 Overdrive'))),
        pointer: 6,
      );
      await sound.settle(tester);
      await finger.moveBy(const Offset(40, 0));
      await finger.up();
      await sound.settle(tester);
      expect(params(1), second);
      await undo(tester, sound);
      expect(params(0), first);
    });

    testLive('a level held as the levels close can be undone', (
      tester,
      sound,
    ) async {
      double level() => sound.bloc.state.tracks.first.volume;
      final before = level();
      await tap(tester, key('board_levels'));
      final finger = await tester.startGesture(
        tester.getCenter(trackTile(0)),
        pointer: 5,
      );
      await finger.moveBy(const Offset(0, 40));
      await finger.moveBy(const Offset(0, 40));
      await sound.settle(tester);
      expect(level(), isNot(before));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await sound.settle(tester);
      await finger.up();
      await sound.settle(tester);
      await undo(tester, sound);
      expect(level(), before);
    });

    for (final (where, levels, on) in [
      ('the speaker', false, () => key('board_speaker')),
      ('a fader', true, () => trackTile(0)),
    ]) {
      testLive('a double tap on $where resets its level, and undo brings it '
          'back', (tester, sound) async {
        double level() => sound.bloc.state.tracks.first.volume;
        if (levels) await tap(tester, key('board_levels'));
        await tester.drag(on(), const Offset(0, 80));
        await sound.settle(tester);
        final turned = level();
        expect(turned, isNot(1));
        for (var i = 0; i < 2; i++) {
          await tester.tap(on());
          await tester.pump(const Duration(milliseconds: 50));
        }
        await sound.settle(tester);
        expect(level(), 1);
        await undo(tester, sound);
        expect(level(), turned);
      });
    }

    testLive('a level turned as another board is opened can be undone', (
      tester,
      sound,
    ) async {
      double level() => sound.bloc.state.tracks.first.volume;
      final before = level();
      final finger = await tester.startGesture(
        tester.getCenter(key('board_speaker')),
        pointer: 5,
      );
      await finger.moveBy(const Offset(0, 40));
      await finger.moveBy(const Offset(0, 40));
      await sound.settle(tester);
      expect(level(), isNot(before));
      await tester.tap(trackTile(1), pointer: 6);
      await sound.settle(tester);
      await finger.up();
      await sound.settle(tester);
      expect(pedal('t1 Reverb'), findsOneWidget);
      await undo(tester, sound);
      expect(level(), before);
      expect(pedal('t0 Reverb'), findsOneWidget);
    });

    testLive('a pedal added to the second of two inputs is on show when they '
        'go into a box', (tester, sound) async {
      await tap(tester, trackTile(3));
      await carry(tester, sound, 't3-0 Compressor', const Offset(960, 60));
      await tap(tester, find.byKey(const ValueKey(('board_add', 1))));
      await tester.tap(find.byKey(const ValueKey(('board_pedal', 'Echo'))));
      await sound.settle(tester);
      expect(sound.own(3, 1), hasLength(4));
      expect(pedal('t3-1 Overdrive'), findsOneWidget);
      await undo(tester, sound);
      expect(sound.own(3, 1), hasLength(3));
      expect(pedal('t3-1 Overdrive'), findsOneWidget);
    });

    testLive('a swap keeps the place, and stays close up', (
      tester,
      sound,
    ) async {
      await tester.tapAt(faceOf(tester, 't0-0 Compressor'));
      await tester.pumpAndSettle();
      await tap(tester, key('board_swap'));
      await tester.tap(find.byKey(const ValueKey(('board_pedal', 'Delay'))));
      await sound.settle(tester);
      expect(sound.own(0, 0), ['modeDelay', 'overdrive']);
      expect(key('board_swap').hitTestable(), findsOneWidget);
      expect(find.text('Delay'), findsWidgets);
    });

    testLive('a knob turns, and undo takes the whole turn back', (
      tester,
      sound,
    ) async {
      List<double> knobs() =>
          (sound.repository.laneEffects(0, 0).last as BuiltInEffect).params;
      final before = [...knobs()];
      await tester.tapAt(faceOf(tester, 't0-0 Overdrive'));
      await tester.pumpAndSettle();
      await tester.drag(key('board_control_1'), const Offset(0, -120));
      await sound.settle(tester);
      expect(knobs(), isNot(before));
      await undo(tester, sound);
      expect(knobs(), before);
    });

    testLive('removed close up, the whole board comes back', (
      tester,
      sound,
    ) async {
      await tester.tapAt(faceOf(tester, 't0-0 Overdrive'));
      await tester.pumpAndSettle();
      await tester.tap(key('board_remove'));
      await sound.settle(tester);
      expect(sound.own(0, 0), hasLength(1));
      expect(key('board_swap'), findsNothing);
      expect(key('board_effects'), findsOneWidget);
    });

    testLive('Effects off silences the input’s and the track’s chains '
        'together', (tester, sound) async {
      bool on(FxAddress at) => fxChainOnAt(sound.repository.state, at);
      const own = FxAddress(stage: FxStage.loop, lane: 0);
      const all = FxAddress(stage: FxStage.track);
      await tester.tap(key('board_effects'));
      await sound.settle(tester);
      expect((on(own), on(all)), (false, false));
      await undo(tester, sound);
      expect((on(own), on(all)), (true, true));
    });

    testLive('undo goes back to the board the edit was on', (
      tester,
      sound,
    ) async {
      await carry(tester, sound, 't0-0 Compressor', const Offset(960, 60));
      await tap(tester, trackTile(2));
      await undo(tester, sound);
      expect(pedal('t0-0 Compressor'), findsOneWidget);
      expect(sound.own(0, 0), hasLength(2));
    });
  });
}
