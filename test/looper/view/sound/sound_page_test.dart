import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/fx_footswitches.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/looper/view/sound/board/board_ends.dart';
import 'package:segno/looper/view/sound/board/board_pedals.dart';
import 'package:segno/looper/view/sound/board/board_popovers.dart';
import 'package:segno/looper/view/sound/board/board_through.dart';
import 'package:segno/looper/view/sound/sound_page.dart';
import 'package:segno/notices/notices.dart';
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

    testSound('every input, track and output has a tile', (
      tester,
      sound,
    ) async {
      await sound.pump(tester, rig: soundBoardRig());
      for (final spot in <SoundSpot>[
        for (var i = 0; i < 3; i++) ChainSpot(FxDestination.liveInput(i)),
        for (var i = 0; i < 8; i++) ChainSpot(FxDestination.recordedTrack(i)),
        const ChainSpot(FxDestination.allTracks()),
        for (var i = 0; i < 2; i++) ChainSpot(FxDestination.output(i)),
      ]) {
        expect(
          find.byKey(ValueKey(('board_tile', spot))),
          findsOneWidget,
          reason: '$spot',
        );
      }
    });

    for (final (what, address, page, id) in [
      (
        'an input',
        const FxAddress(stage: FxStage.input),
        const SoundPage(initial: FxDestination.liveInput(0)),
        'm1',
      ),
      (
        'a track',
        const FxAddress(stage: FxStage.track),
        const SoundPage(),
        't0 Reverb',
      ),
      (
        'a take',
        const FxAddress(stage: FxStage.loop, lane: 0),
        const SoundPage(),
        't0-0 1 Overdrive',
      ),
    ]) {
      testSound('the pedals of $what held off for room are off, and a tap on '
          'one stores nothing', (tester, sound) async {
        final rig = soundPedalRig();
        when(sound.repository.allMonitors).thenReturn({
          0: InputMonitor(
            input: 0,
            effects: [soundPedal('m1', 'Overdrive', enabled: false)],
          ),
        });
        when(() => sound.repository.fxChainHeld(address)).thenReturn(true);
        final chain = fxChainAt(rig, address);
        when(() => sound.repository.trackEffects(address.index))
            .thenReturn(chain);
        when(() => sound.repository.laneEffects(address.index, 0))
            .thenReturn(chain);
        when(() => sound.repository.fxHeldChainFits(address)).thenReturn(false);
        await sound.pump(
          tester,
          rig: LooperState(
            tracks: rig.tracks,
            status: rig.status,
            outputBusCount: rig.outputBusCount,
            fxHeld: {address},
          ),
          page: page,
          cursor: 0,
        );
        final shown = tester
            .widgetList<BoardPedalView>(find.byType(BoardPedalView))
            .map((view) => view.pedal)
            .where((pedal) => pedal.home.address == address);
        expect(shown, isNotEmpty);
        expect(shown.map((pedal) => pedal.chainOn), everyElement(isFalse));

        final art = tester.getRect(soundPedalArt(id));
        await tester.tapAt(art.bottomCenter - const Offset(0, 40));
        await tester.pump();
        verify(() => sound.repository.fxHeldChainFits(address)).called(1);
        verifyNever(
          () => sound.repository.setMonitorChainEnabled(
            input: any(named: 'input'),
            enabled: any(named: 'enabled'),
          ),
        );
        verifyNever(
          () => sound.repository.setTrackChainEnabled(
            channel: any(named: 'channel'),
            enabled: any(named: 'enabled'),
          ),
        );
        verifyNever(
          () => sound.repository.setLaneChainEnabled(
            channel: any(named: 'channel'),
            lane: any(named: 'lane'),
            enabled: any(named: 'enabled'),
          ),
        );
        // Nor the pedal's own switch, off in the take and the input here.
        verifyNever(
          () => sound.repository.setMonitorEffectEnabled(
            input: any(named: 'input'),
            index: any(named: 'index'),
            enabled: any(named: 'enabled'),
          ),
        );
        verifyNever(
          () => sound.repository.setLaneEffectEnabled(
            channel: any(named: 'channel'),
            lane: any(named: 'lane'),
            index: any(named: 'index'),
            enabled: any(named: 'enabled'),
          ),
        );
        await tester.pumpAndSettle(const Duration(seconds: 1));
      });
    }

    testSound('undoing the tap that brought a held take back leaves its switch '
        'on', (tester, sound) async {
      const take = FxAddress(stage: FxStage.loop, lane: 0);
      final rig = soundPedalRig();
      when(() => sound.repository.fxChainHeld(take)).thenReturn(true);
      when(() => sound.repository.fxHeldChainFits(take)).thenReturn(true);
      when(() => sound.repository.laneEffects(0, 0))
          .thenReturn(fxChainAt(rig, take));
      when(
        () => sound.repository.setLaneChainEnabled(
          channel: 0,
          lane: 0,
          enabled: any(named: 'enabled'),
        ),
      ).thenReturn(EngineResult.ok);
      when(
        () => sound.repository.setLaneEffectEnabled(
          channel: 0,
          lane: 0,
          index: any(named: 'index'),
          enabled: any(named: 'enabled'),
        ),
      ).thenReturn(EngineResult.ok);
      when(
        () => sound.repository.settleFxRecipes(
          waitForCallback: any(named: 'waitForCallback'),
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((_) async => EngineResult.ok);
      await sound.pump(
        tester,
        rig: LooperState(
          tracks: rig.tracks,
          status: rig.status,
          outputBusCount: rig.outputBusCount,
          fxHeld: {take},
        ),
        cursor: 0,
      );
      final art = tester.getRect(soundPedalArt('t0-0 1 Overdrive'));
      await tester.tapAt(art.bottomCenter - const Offset(0, 40));
      await tester.pump();
      verify(
        () => sound.repository.setLaneChainEnabled(
          channel: 0,
          lane: 0,
          enabled: true,
        ),
      ).called(1);
      await tester.pumpAndSettle(const Duration(seconds: 1));
      await tap(tester, key('board_undo'));
      verifyNever(
        () => sound.repository.setLaneChainEnabled(
          channel: 0,
          lane: 0,
          enabled: false,
        ),
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));
    });

    testSound('switching all effects off also switches off a take held off for '
        'room, so it does not come back', (tester, sound) async {
      const take = FxAddress(stage: FxStage.loop, lane: 0);
      final rig = soundPedalRig();
      when(() => sound.repository.fxChainHeld(take)).thenReturn(true);
      when(() => sound.repository.trackEffects(0))
          .thenReturn(fxChainAt(rig, const FxAddress(stage: FxStage.track)));
      when(() => sound.repository.laneEffects(0, 0))
          .thenReturn(fxChainAt(rig, take));
      when(
        () => sound.repository.setTrackChainEnabled(channel: 0, enabled: false),
      ).thenReturn(EngineResult.unsupported);
      when(
        () => sound.repository.setLaneChainEnabled(
          channel: 0,
          lane: 0,
          enabled: false,
        ),
      ).thenReturn(EngineResult.unsupported);
      await sound.pump(
        tester,
        rig: LooperState(
          tracks: rig.tracks,
          status: rig.status,
          outputBusCount: rig.outputBusCount,
          fxHeld: {take},
        ),
        cursor: 0,
      );
      await tap(tester, key('board_effects'));
      verify(
        () => sound.repository.setTrackChainEnabled(channel: 0, enabled: false),
      ).called(1);
      verify(
        () => sound.repository.setLaneChainEnabled(
          channel: 0,
          lane: 0,
          enabled: false,
        ),
      ).called(1);
      await tester.pumpAndSettle(const Duration(seconds: 1));
    });

    testSound('only the levels have the backing and the click', (
      tester,
      sound,
    ) async {
      Finder player(SoundPlayer player) =>
          find.byKey(ValueKey(('board_tile', PlayerSpot(player) as SoundSpot)));
      await sound.pump(tester, rig: soundBoardRig());
      expect(player(SoundPlayer.backing), findsNothing);
      expect(player(SoundPlayer.click), findsNothing);
      await tap(tester, key('board_levels'));
      for (final each in SoundPlayer.values) {
        expect(tester.getSize(player(each)).height, greaterThan(800));
      }
      await tester.drag(player(SoundPlayer.backing), const Offset(0, 80));
      await tester.pumpAndSettle();
      verify(() => sound.backing.setLevel(any())).called(greaterThan(0));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(player(SoundPlayer.backing), findsNothing);
    });

    testSound("a track's tile shows its name, once it has one", (
      tester,
      sound,
    ) async {
      await sound.pump(tester, rig: soundPedalRig(), cursor: 0);
      Finder text(int channel, String words) =>
          find.descendant(of: trackTile(channel), matching: find.text(words));
      expect(text(1, 'BOOM'), findsOneWidget);
      expect(text(1, '2'), findsOneWidget);
      expect(text(6, '7'), findsOneWidget);
      expect(text(6, 'Track 7'), findsNothing);
      // Seven inputs: the first, and how many more.
      expect(text(3, '+6'), findsOneWidget);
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
      // Its tile, and the board's heading.
      expect(find.text('RC20'), findsNWidgets(2));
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

    testSound('only a track’s own board has Monitor through track', (
      tester,
      sound,
    ) async {
      await sound.pump(tester, rig: soundPedalRig(), cursor: 0);
      expect(key('board_through'), findsOneWidget);
      for (final other in [
        const FxDestination.liveInput(0),
        const FxDestination.allTracks(),
        const FxDestination.output(0),
      ]) {
        await tester.ensureVisible(tile(other));
        await tap(tester, tile(other));
        expect(key('board_through'), findsNothing, reason: '$other');
      }
    });

    testSound('Monitor through track says it has no room beside the setting, '
        'until the menu closes', (tester, sound) async {
      when(
        () => sound.repository.setMonitorThrough(
          channel: 0,
          mode: MonitorThrough.armed,
        ),
      ).thenReturn(EngineResult.capacity);
      await sound.pump(tester, rig: soundPedalRig(), cursor: 0);
      await tap(tester, key('board_through'));
      final menu = tester.getSize(find.byType(BoardThroughMenu));
      await tap(tester, find.byKey(const ValueKey(MonitorThrough.armed)));
      expect(
        find.text('Not enough processing left to turn this on'),
        findsOneWidget,
      );
      expect(key('board_through_mark'), findsOneWidget);
      expect(tester.getSize(find.byType(BoardThroughMenu)), menu);
      expect(find.byType(Dialog), findsNothing);
      await tap(tester, key('board_through'));
      expect(
        find.text('Not enough processing left to turn this on'),
        findsNothing,
      );
      expect(key('board_through_mark'), findsNothing);
    });

    testSound('Monitor through track at rest shows its choice alone, marked '
        'while it does nothing', (tester, sound) async {
      await sound.pump(tester, rig: soundThroughRig(), cursor: 0);
      Finder inLine(Finder finder) =>
          find.descendant(of: key('board_through'), matching: finder);
      expect(inLine(find.text('Armed')), findsOneWidget);
      expect(find.textContaining('On in Record mode'), findsNothing);
      expect(key('board_through_mark'), findsNothing);

      sound.changes.add(soundThroughRig(armedTrack: 0, held: true));
      await tester.pumpAndSettle();
      expect(key('board_through_mark'), findsOneWidget);
      expect(find.textContaining('Ignored for now'), findsNothing);
      await tap(tester, key('board_through'));
      expect(find.textContaining('Ignored for now'), findsOneWidget);
    });

    for (final (locale, large) in [
      (const Locale('en'), false),
      (const Locale('en'), true),
      (const Locale('es'), false),
      (const Locale('es'), true),
    ]) {
      testSound('the menu of Monitor through track has one margin and one '
          'size in $locale${large ? ', large text' : ''}', (
        tester,
        sound,
      ) async {
        await sound.pump(
          tester,
          rig: soundThroughRig(armedTrack: 0),
          cursor: 0,
          locale: locale,
          largeText: large,
        );
        await tap(tester, key('board_through'));
        final l10n = lookupAppLocalizations(locale);
        final menu = find.ancestor(
          of: find.byType(BoardThroughMenu),
          matching: find.byType(BoardPopover),
        );
        final box = tester.getRect(menu);
        Rect words(String text) => tester.getRect(
          find.descendant(of: menu, matching: find.text(text)),
        );
        final title = words(l10n.monitorThrough);
        expect(title.left - box.left, moreOrLessEquals(34, epsilon: 1));
        final cells = [
          for (final mode in MonitorThrough.values)
            tester.getRect(find.byKey(ValueKey(mode))),
        ];
        expect(cells.first.left, moreOrLessEquals(title.left, epsilon: 1));
        expect(box.right - cells.last.right, moreOrLessEquals(34, epsilon: 1));
        for (final (i, mode) in MonitorThrough.values.indexed) {
          final label = words(monitorThroughLabel(l10n, mode));
          expect(cells[i].width, moreOrLessEquals(cells.first.width));
          expect(label.height, lessThan(large ? 48 : 40), reason: mode.name);
          expect(label.left - cells[i].left, greaterThanOrEqualTo(8));
          expect(cells[i].right - label.right, greaterThanOrEqualTo(8));
        }
        for (final (rig, sentence) in [
          (soundThroughRig(armedTrack: 0), l10n.monitorThroughWhileArmed),
          (soundThroughRig(), l10n.monitorThroughWhileArmed),
          (
            soundThroughRig(
              mode: MonitorThrough.recording,
              change: (track) =>
                  soundTrackWith(track, state: TrackState.recording),
            ),
            l10n.monitorThroughActive,
          ),
          (soundPedalRig(), l10n.monitorThroughIsOff),
          (
            soundThroughRig(
              armedTrack: 0,
              change: (track) => soundTrackWith(track, chainOn: false),
            ),
            l10n.monitorThroughEffectsOff,
          ),
        ]) {
          sound.changes.add(rig);
          await tester.pumpAndSettle();
          final said = words(sentence);
          expect(tester.getRect(menu), box, reason: sentence);
          expect(said.left, moreOrLessEquals(title.left, epsilon: 1));
          expect(said.right, lessThanOrEqualTo(cells.last.right + 1));
          expect(
            box.bottom - said.bottom,
            moreOrLessEquals(title.top - box.top, epsilon: 3),
            reason: sentence,
          );
        }
        expect(box.left, greaterThan(0));
        expect(box.right, lessThan(tester.getRect(key('board_through')).left));
        expect(box.bottom, lessThan(tester.getRect(trackTile(0)).top));
      });

      testSound('the line of Monitor through track ends inside the tiles in '
          '$locale${large ? ', large text' : ''}', (tester, sound) async {
        await sound.pump(
          tester,
          rig: soundPedalRig(),
          cursor: 0,
          locale: locale,
          largeText: large,
        );
        final l10n = lookupAppLocalizations(locale);
        final edge = tester.getRect(tile(const FxDestination.output(1))).right;
        final middle = tester.getCenter(key('board_speaker')).dx;
        Rect line(MonitorThrough mode) => tester
            .getRect(
              find.descendant(
                of: key('board_through'),
                matching: find.text(l10n.monitorThroughShort),
              ),
            )
            .expandToInclude(
              tester.getRect(
                find.descendant(
                  of: key('board_through'),
                  matching: find.text(monitorThroughLabel(l10n, mode)),
                ),
              ),
            );
        expect(
          line(MonitorThrough.off).center.dx,
          moreOrLessEquals(middle, epsilon: 1),
        );
        for (final (mode, held) in [
          (MonitorThrough.armed, false),
          (MonitorThrough.recording, false),
          (MonitorThrough.recording, true),
        ]) {
          sound.changes.add(
            soundThroughRig(mode: mode, armedTrack: 0, held: held),
          );
          await tester.pumpAndSettle();
          expect(line(mode).right, lessThanOrEqualTo(edge + 0.5));
          expect(line(mode).left, greaterThanOrEqualTo(1535.5));
        }
      });
    }

    testSound('the menu of Monitor through track names every input in full', (
      tester,
      sound,
    ) async {
      when(sound.repository.allMonitors)
          .thenReturn({for (var i = 0; i < 4; i++) i: InputMonitor(input: i)});
      await sound.pump(
        tester,
        rig: soundThroughRig(
          armedTrack: 0,
          change: (track) => soundTrackWith(track, inputs: const [0, 1, 2, 3]),
        ),
        cursor: 0,
        locale: const Locale('es'),
      );
      final names = tester.element(find.byType(SoundPage)).read<InputsCubit>();
      for (var i = 0; i < 4; i++) {
        await names.rename(i, 'Vocal microphone ${i + 1}');
      }
      await tap(tester, key('board_through'));
      expect(
        find.descendant(
          of: find.byType(BoardThroughMenu),
          matching: find.textContaining('Vocal microphone 4'),
        ),
        findsOneWidget,
      );
      expect(
        clippedTexts(tester, within: find.byType(BoardThroughMenu)),
        isEmpty,
      );
    });

    testSound('Monitor through track is read out with what it does now', (
      tester,
      sound,
    ) async {
      final handle = tester.ensureSemantics();
      await sound.pump(
        tester,
        rig: soundThroughRig(armedTrack: 0, held: true),
        cursor: 0,
      );
      expect(
        find.bySemanticsLabel(
          'Monitor through track, Armed. '
          'Ignored for now: not enough processing left',
        ),
        findsOneWidget,
      );
      handle.dispose();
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

    testSound('the outputs of an input stand clear of its cable', (
      tester,
      sound,
    ) async {
      when(sound.repository.allMonitors).thenReturn({
        0: const InputMonitor(input: 0, outputMask: 0xF, mode: MonitorMode.on),
      });
      await sound.pump(
        tester,
        rig: soundPedalRig(),
        page: const SoundPage(initial: FxDestination.liveInput(0)),
        named: false,
      );
      expect(find.text('Outputs 1–2\nOutputs 3–4'), findsOneWidget);
      // The splitter reaches from 1554 to 1600 of the board.
      final speaker = tester.getRect(key('board_speaker'));
      final outputs = tester.getRect(key('board_outputs'));
      expect(outputs.center.dx, moreOrLessEquals(speaker.center.dx));
      expect(outputs.width / speaker.width * 280 / 2, lessThan(1722 - 1600));
    });

    testSound('an input the interface lacks is named where a track records '
        'it, and can be switched off', (tester, sound) async {
      await sound.pump(
        tester,
        rig: soundPedalRig(inputChannels: 1),
        page: const SoundPage(initial: FxDestination.recordedTrack(4)),
      );
      await tap(tester, find.byType(BoardSource));
      final row = key('board_from_1');
      expect(
        find.descendant(of: row, matching: find.text('Not on this interface')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: key('board_from_0'),
          matching: find.text('Not on this interface'),
        ),
        findsNothing,
      );
      await tap(tester, row);
      verify(
        () => sound.bloc.add(
          const LooperRecordingInputChanged(4, 1, selected: false),
        ),
      ).called(1);
    });

    testSound('a recording from an input the interface lacks says so under '
        "the input's name", (tester, sound) async {
      await sound.pump(
        tester,
        rig: soundPedalRig(inputChannels: 1),
        page: const SoundPage(initial: FxDestination.recordedTrack(2)),
      );
      Finder source(String name) => find.ancestor(
        of: find.text(name),
        matching: find.byType(BoardSource),
      );
      final note = find.text('Not on this interface');
      expect(
        find.descendant(of: source('Vocal mic'), matching: note),
        findsOneWidget,
      );
      expect(
        find.descendant(of: source('Guitar'), matching: note),
        findsNothing,
      );
    });

    testSound('an output the interface lacks is named where a track plays '
        'through it', (tester, sound) async {
      await sound.pump(tester, rig: soundBoardRig(outputChannels: 2));
      await tap(tester, key('board_outputs'));
      expect(
        find.descendant(
          of: key('board_output_1'),
          matching: find.text('Not on this interface'),
        ),
        findsOneWidget,
      );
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

    testSound('Escape closes a ? bubble, then the menu it is in (SEG-290)', (
      tester,
      sound,
    ) async {
      await sound.pump(
        tester,
        rig: soundPedalRig(),
        page: const SoundPage(initial: FxDestination.liveInput(0)),
      );
      final l10n = lookupAppLocalizations(const Locale('en'));
      await tap(tester, key('board_outputs'));
      await tap(tester, key('explain_${l10n.soundHearLive}'));
      expect(key('explain_bubble'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(key('explain_bubble'), findsNothing);
      expect(find.text(l10n.soundHearLive).hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text(l10n.soundHearLive).hitTestable(), findsNothing);
      expect(key('explain_scrim'), findsNothing);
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
      expect(find.text('GUITAR'), findsNWidgets(2));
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
      Future<void> Function(WidgetTester tester, LiveSound sound) body, {
      Set<PedalCtrlJack> ctrl = const {},
    }) => testWidgets(name, (tester) async {
      final sound = LiveSound();
      await sound.pump(
        tester,
        ctrl: ctrl,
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
              (2, []),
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

    testLive('Solo is on a single track’s board alone, and a second tap '
        'takes it off', (tester, sound) async {
      bool solo() => sound.repository.state.tracks[0].solo;
      double veil(int track) => tester
          .widget<AnimatedOpacity>(
            find.byKey(ValueKey(('board_silenced', track))),
          )
          .opacity;
      expect(veil(1), 0);
      for (final on in [true, false]) {
        await tester.tap(key('board_solo'));
        await sound.settle(tester);
        expect(solo(), on);
        expect((veil(0), veil(1)), (0, on ? 1 : 0));
      }
      for (final other in const [
        FxDestination.liveInput(0),
        FxDestination.allTracks(),
        FxDestination.output(0),
      ]) {
        await tap(tester, tile(other));
        expect(key('board_solo'), findsNothing, reason: '$other');
        expect(key('board_trails'), findsNothing, reason: '$other');
      }
    });

    testLive('Trails sets every pedal of the board, a new one follows, and one '
        'undo puts each back', (tester, sound) async {
      final repository = sound.repository;
      Set<FxPlacement> set() => {
        for (final fx in [
          ...repository.laneEffects(0, 0),
          ...repository.trackEffects(0),
        ])
          fx.placement,
      };
      final own = repository.laneEffects(0, 0).map((fx) => fx.placement);
      final before = [...own];
      Future<void> trails({required bool on}) async {
        await tap(tester, key('board_trails'));
        await tester.tap(find.byKey(ValueKey(('board_trails', on))));
        await sound.settle(tester);
        await tap(tester, key('board_trails'));
      }

      await trails(on: false);
      expect(set(), {FxPlacement.pre});
      await undo(tester, sound);
      expect(repository.laneEffects(0, 0).map((fx) => fx.placement), before);
      await trails(on: true);
      expect(set(), {FxPlacement.post});
    });

    testLive('a pedal is given a footswitch, moved to another and freed, each '
        'one step', (tester, sound) async {
      const target = FxSlotTarget(
        address: FxAddress(stage: FxStage.loop, lane: 0),
        slotId: 't0-0 Overdrive',
      );
      FxFootswitches now() => FxFootswitches(
        sound.control.state.globalBindings,
        sound.control.state.pedalSetup.external,
      );
      Finder on(FxFootswitch each) =>
          find.byKey(ValueKey(('board_footswitch', each)));
      final third = ConsoleFootswitch.all[2];
      const jack = JackFootswitch(PedalCtrlJack.ctrl1, 0);
      await tester.tapAt(faceOf(tester, 't0-0 Overdrive'));
      await tester.pumpAndSettle();
      await tap(tester, key('board_footswitch'));
      expect(find.text('No footswitch'), findsOneWidget);
      expect(on(const JackFootswitch(PedalCtrlJack.ctrl2, 0)), findsNothing);

      await tap(tester, on(third));
      expect(now().of(target), [third]);
      expect(find.text('Track 3 turns Overdrive on and off'), findsOneWidget);
      await tap(tester, on(jack));
      expect(now().of(target), [jack]);
      expect(find.text('CTRL 1 turns Overdrive on and off'), findsOneWidget);
      await tap(tester, key('board_footswitch_none'));
      expect(now().of(target), isEmpty);

      await undo(tester, sound);
      expect(now().of(target), [jack]);
      await undo(tester, sound);
      expect(now().of(target), [third]);
      await undo(tester, sound);
      expect(now().of(target), isEmpty);

      sound.control.fill();
      await tap(tester, key('board_footswitch'));
      await tap(tester, on(third));
      expect(now().of(target), isEmpty);
      expect(
        BlocProvider.of<NoticesCubit>(tester.element(find.byType(SoundPage)))
            .state
            .message
            ?.notice
            .id,
        AppNoticeId.fxBindOverBudget,
      );
    }, ctrl: {PedalCtrlJack.ctrl1});

    testLive("a track's board says its own footswitch, and takes another "
        'beside it', (tester, sound) async {
      const target = FxChainTarget(FxAddress(stage: FxStage.track));
      FxFootswitches now() => FxFootswitches(
        sound.control.state.globalBindings,
        sound.control.state.pedalSetup.external,
      );
      Finder says(String words) => find.descendant(
        of: key('board_whole_footswitch'),
        matching: find.text(words),
      );
      final FxFootswitch fifth = ConsoleFootswitch.all[4];
      expect(says('Track 1'), findsOneWidget);
      await tap(tester, key('board_whole_footswitch'));
      expect(
        find.text("Track 1 turns GUITAR's effects on and off"),
        findsOneWidget,
      );
      expect(key('board_footswitch_none'), findsNothing);
      await tap(tester, find.byKey(ValueKey(('board_footswitch', fifth))));
      expect(now().of(target), [ConsoleFootswitch.all[0], fifth]);
      // Several are said by their numbers, which leaves the title its room.
      expect(says('1, 5'), findsOneWidget);
      expect(
        find.bySemanticsLabel('Footswitch, Track 1, Track 5'),
        findsOneWidget,
      );
      await undo(tester, sound);
      expect(says('Track 1'), findsOneWidget);
    });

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

    testLive('Monitor through track is set and saved, ends no take, and undo '
        'takes it back', (tester, sound) async {
      // Room for it beside the third and fourth tracks' effects.
      for (final lane in [0, 1]) {
        sound.repository.setLaneEffects(
          channel: 1,
          lane: lane,
          effects: const [],
        );
      }
      sound.repository.setTrackEffects(channel: 1, effects: const []);
      await sound.monitors.setMode(0, MonitorMode.on);
      final records = sound.engine.recordCalls;
      await tap(tester, key('board_through'));
      await tester.tap(find.byKey(const ValueKey(MonitorThrough.recording)));
      await sound.settle(tester);
      expect(sound.repository.monitorThrough(0), MonitorThrough.recording);
      expect(await sound.settings.loadTrackMonitorThrough(0), 'recording');
      expect(find.text('Starts when this track records'), findsOneWidget);
      expect(sound.engine.recordCalls, records);
      await undo(tester, sound);
      expect(sound.repository.monitorThrough(0), MonitorThrough.off);
      expect(await sound.settings.loadTrackMonitorThrough(0), isNull);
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

    testLive('dropped between pedals of a preset that is off it stays on, a '
        'tap there changes it alone, and undo takes both back', (
      tester,
      sound,
    ) async {
      const off = FxRack(id: 'preset', name: 'Preset', bypassed: true);
      const loud = FxChannels(level: 4);
      final before = [
        soundPedal('gate', 'Compressor').inRack(off),
        soundPedal('other', 'Delay').inRack(off),
        soundPedal('last', 'Chorus').copyWith(channels: loud).inRack(off),
        soundPedal('mine', 'Delay'),
      ];
      sound.repository.setLaneEffects(channel: 0, lane: 0, effects: before);
      await sound.settle(tester);
      List<TrackEffect> chain() => sound.repository.laneEffects(0, 0);
      List<String?> lit() => [
        for (final fx in chain())
          if (fx.effectiveEnabled) fx.slotId,
      ];
      Future<void> press(String id) async {
        final art = tester.getRect(soundPedalArt(id));
        await tester.tapAt(art.bottomCenter - const Offset(0, 40));
        await sound.settle(tester);
      }

      expect(lit(), ['mine']);
      await carry(
        tester,
        sound,
        'mine',
        tester.getRect(soundPedalArt('last')).centerLeft,
      );
      expect(chain().map((fx) => fx.slotId), ['gate', 'other', 'mine', 'last']);
      expect(lit(), ['mine']);
      expect(chain().map((fx) => fx.channels.level), everyElement(1));
      await press('mine');
      expect(lit(), isEmpty);
      await press('mine');
      expect(lit(), ['mine']);
      await undo(tester, sound);
      await undo(tester, sound);
      await undo(tester, sound);
      expect(chain(), before);

      await press('other');
      expect(lit(), ['other', 'mine']);
      await undo(tester, sound);
      expect(chain(), before);
    });

    testLive('a tap with effects off lights the pedal tapped alone', (
      tester,
      sound,
    ) async {
      final before = [
        soundPedal('a', 'Compressor').copyWith(enabled: false),
        soundPedal('b', 'Delay'),
        soundPedal('c', 'Chorus'),
      ];
      const own = FxAddress(stage: FxStage.loop, lane: 0);
      sound.repository.setLaneEffects(channel: 0, lane: 0, effects: before);
      await sound.settle(tester);
      List<TrackEffect> chain() => sound.repository.laneEffects(0, 0);
      bool on() => fxChainOnAt(sound.repository.state, own);
      await tester.tap(key('board_effects'));
      await sound.settle(tester);
      expect(on(), isFalse);

      final art = tester.getRect(soundPedalArt('a'));
      await tester.tapAt(art.bottomCenter - const Offset(0, 40));
      await sound.settle(tester);
      expect(on(), isTrue);
      expect(
        [for (final fx in chain()) fx.effectiveEnabled],
        [true, false, false],
      );
      await undo(tester, sound);
      expect(on(), isFalse);
      expect(chain(), before);
    });

    testLive('a preset that is off reads as effects off, and comes back as '
        'it was', (tester, sound) async {
      const off = FxRack(id: 'preset', name: 'Preset', bypassed: true);
      final before = [
        soundPedal('a', 'Compressor').inRack(off),
        soundPedal('b', 'Delay').copyWith(enabled: false).inRack(off),
      ];
      sound.repository
        ..setLaneEffects(channel: 0, lane: 0, effects: before)
        ..setTrackEffects(channel: 0, effects: const []);
      await sound.settle(tester);
      List<TrackEffect> chain() => sound.repository.laneEffects(0, 0);
      expect(find.text('Effects are off'), findsOneWidget);
      await tester.tap(key('board_effects'));
      await sound.settle(tester);
      expect([for (final fx in chain()) fx.effectiveEnabled], [true, false]);
      expect(find.text('Effects off'), findsOneWidget);
      await undo(tester, sound);
      expect(chain(), before);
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

    testLive('a tile under the pedal in the hand shows its drop edge alone, '
        'with no tile edge over it', (tester, sound) async {
      BoxDecoration over() =>
          tester
                  .widget<AnimatedContainer>(
                    find.descendant(
                      of: trackTile(1),
                      matching: find.byWidgetPredicate(
                        (w) =>
                            w is AnimatedContainer &&
                            w.foregroundDecoration != null,
                      ),
                    ),
                  )
                  .foregroundDecoration!
              as BoxDecoration;
      expect(over().border, isNotNull);
      final finger = await tester.startGesture(
        faceOf(tester, 't0-0 Compressor'),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await finger.moveTo(tester.getCenter(trackTile(1)));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect(over().border, isNull);
      await finger.up();
      await sound.settle(tester);
      expect(over().border, isNotNull);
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

    Finder boardCase({required bool shared}) =>
        find.byKey(ValueKey(('board_case', shared)));

    testLive('a tap on the case opens the shared pedals and folds the own '
        'ones, and a tap on the input goes back', (tester, sound) async {
      await tap(tester, trackTile(3));
      expect(boardCase(shared: true).hitTestable(), findsOneWidget);
      expect(boardCase(shared: false).hitTestable(), findsNothing);
      final folded = tester.getRect(soundPedalArt('t3 Reverb')).size;
      await tap(tester, boardCase(shared: true));
      expect(boardCase(shared: true).hitTestable(), findsNothing);
      expect(boardCase(shared: false).hitTestable(), findsOneWidget);
      expect(
        tester.getRect(soundPedalArt('t3 Reverb')).size.height,
        greaterThan(folded.height * 2),
      );
      await tap(tester, key('board_input_0'));
      expect(boardCase(shared: true).hitTestable(), findsOneWidget);
      expect(tester.getRect(soundPedalArt('t3 Reverb')).size, folded);
    });

    testLive('a pedal dropped on the case goes to the end of what is in it, '
        'and undo brings it back', (tester, sound) async {
      await tap(tester, trackTile(3));
      final (own, shared) = (sound.own(3, 0), sound.shared(3));
      await carry(
        tester,
        sound,
        't3-0 Compressor',
        tester.getCenter(boardCase(shared: true)),
      );
      expect(sound.own(3, 0), hasLength(own.length - 1));
      expect(sound.shared(3), hasLength(shared.length + 1));
      expect(sound.shared(3).take(shared.length), shared);
      await undo(tester, sound);
      expect(sound.own(3, 0), own);
      expect(sound.shared(3), shared);
      expect(boardCase(shared: true).hitTestable(), findsOneWidget);
    });

    testLive('an undo leaves a shared pedal seen close up open', (
      tester,
      sound,
    ) async {
      await tap(tester, trackTile(3));
      await tap(tester, boardCase(shared: true));
      await tester.tapAt(faceOf(tester, 't3 Reverb'));
      await tester.pumpAndSettle();
      final before = sound.repository.trackEffects(3);
      final knob = await tester.startGesture(
        tester.getCenter(key('board_control_0')),
      );
      await knob.moveBy(const Offset(40, 0));
      await knob.moveBy(const Offset(40, 0));
      await knob.up();
      await sound.settle(tester);
      expect(sound.repository.trackEffects(3), isNot(before));
      await undo(tester, sound);
      expect(sound.repository.trackEffects(3), before);
      expect(key('board_swap').hitTestable(), findsOneWidget);
    });

    testLive('a pedal added to an empty group stands on the board', (
      tester,
      sound,
    ) async {
      await tap(tester, trackTile(3));
      sound.repository.setTrackEffects(channel: 3, effects: const []);
      await sound.settle(tester);
      expect(sound.shared(3), isEmpty);
      await tester.tap(find.byType(BoardAddButton).last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey(('board_pedal', 'Delay'))));
      await sound.settle(tester);
      expect(sound.shared(3), hasLength(1));
      expect(boardCase(shared: true).hitTestable(), findsNothing);
      expect(boardCase(shared: false).hitTestable(), findsOneWidget);
    });

    testLive('an undo opens the pedals it is about', (tester, sound) async {
      await tap(tester, trackTile(3));
      await tap(tester, boardCase(shared: true));
      final shared = sound.shared(3);
      await tester.tap(find.byType(BoardAddButton).last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey(('board_pedal', 'Delay'))));
      await sound.settle(tester);
      expect(sound.shared(3), hasLength(shared.length + 1));
      expect(boardCase(shared: false).hitTestable(), findsOneWidget);
      await tap(tester, boardCase(shared: false));
      await undo(tester, sound);
      expect(sound.shared(3), shared);
      expect(boardCase(shared: false).hitTestable(), findsOneWidget);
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

    group('with as many pedals as a chain holds', () {
      const names = ['Compressor', 'Overdrive', 'Chorus', 'Delay'];

      /// Fills the chain of the first track, whose own pedals come before it.
      Future<List<String>> fill(
        WidgetTester tester,
        LiveSound sound, [
        int count = kTrackEffectMax,
      ]) async {
        final effects = [
          for (var i = 0; i < count; i++) soundPedal('many $i', names[i % 4]),
        ];
        sound.repository.setTrackEffects(channel: 0, effects: effects);
        await sound.settle(tester);
        return [for (final fx in effects) fx.slotId!];
      }

      List<String> ids(LiveSound sound) => [
        for (final fx in sound.repository.trackEffects(0)) fx.slotId!,
      ];
      double high(WidgetTester tester, String id) =>
          tester.getRect(soundPedalArt(id)).height;

      testLive('a tap on a pedal in any row opens it', (tester, sound) async {
        await fill(tester, sound);
        const id = 'many 40';
        await tester.tapAt(
          tester.getRect(soundPedalArt(id)).topCenter + const Offset(0, 20),
        );
        await sound.settle(tester);
        expect(key('board_swap').hitTestable(), findsOneWidget);
        // Its small picture, far along the row, is on the page.
        final thumb = find.byKey(const ValueKey(('board_thumb', id)));
        expect(tester.getCenter(thumb).dx, inInclusiveRange(0, 1920));
        expect(tester.takeException(), isNull);
      });

      testLive('a pedal goes from one row into another; undo puts it back', (
        tester,
        sound,
      ) async {
        final before = await fill(tester, sound);
        final to = tester.getCenter(soundPedalArt('many 50'));
        await carry(tester, sound, 'many 1', to);
        final after = ids(sound);
        expect(after, unorderedEquals(before));
        expect(after.indexOf('many 1'), inInclusiveRange(48, 51));
        await undo(tester, sound);
        expect(ids(sound), before);
      });

      testLive('a small pedal grows round the finger', (tester, sound) async {
        await fill(tester, sound);
        final small = high(tester, 'many 40');
        final at = tester.getCenter(soundPedalArt('many 40'));
        final finger = await tester.startGesture(at);
        await tester.pump(const Duration(milliseconds: 300));
        await finger.moveTo(at + const Offset(20, 0));
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        final held = tester.getRect(soundPedalArt('many 40'));
        expect(held.height, greaterThan(small * 1.5));
        expect(held.contains(at + const Offset(20, 0)), isTrue);
        await finger.cancel();
        await sound.settle(tester);
        expect(high(tester, 'many 40'), moreOrLessEquals(small, epsilon: 1));
      });

      testLive('the shelf says the chain is full, and offers a swap', (
        tester,
        sound,
      ) async {
        await fill(tester, sound);
        final shelf = find.byKey(const ValueKey(('board_pedal', 'Delay')));
        await tap(tester, find.byKey(const ValueKey(('board_add', 0))));
        expect(find.text('This chain is full'), findsOneWidget);
        await tester.tap(shelf, warnIfMissed: false);
        await sound.settle(tester);
        expect(ids(sound), hasLength(kTrackEffectMax));
        await tap(tester, key('board_shelf_close'));
        await tester.tapAt(faceOf(tester, 't0-0 Overdrive'));
        await sound.settle(tester);
        await tap(
          tester,
          find.byKey(const ValueKey(('board_thumb', 'many 0'))),
        );
        await tap(tester, key('board_swap'));
        expect(find.text('This chain is full'), findsNothing);
        await tester.tap(shelf);
        await sound.settle(tester);
        expect(sound.shared(0).first, isNot('compressor'));
        expect(ids(sound), hasLength(kTrackEffectMax));
      });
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
      // One more than fits a row beside another input's.
      sound.repository
        ..setLaneEffects(
          channel: 1,
          lane: 0,
          effects: [for (var i = 0; i < 8; i++) soundPedal('long $i', 'Delay')],
        )
        ..setLaneEffects(
          channel: 1,
          lane: 1,
          effects: [soundPedal('other', 'Delay')],
        );
      await tap(tester, trackTile(1));
      await sound.settle(tester);
      expect(key('board_input_0'), findsOneWidget);
      await carry(tester, sound, 'long 0', const Offset(960, 60));
      expect(key('board_input_0'), findsNothing);
      await tester.tapAt(
        tester.getRect(soundPedalArt('other')).topCenter + const Offset(0, 20),
      );
      await tester.pumpAndSettle();
      expect(key('board_swap').hitTestable(), findsOneWidget);
      await undo(tester, sound);
      expect(tester.takeException(), isNull);
      expect(pedal('long 0'), findsOneWidget);
      expect(key('board_swap'), findsNothing);
    });

    testLive('the inputs not picked say how many pedals they have', (
      tester,
      sound,
    ) async {
      await tap(tester, trackTile(3));
      Finder count(int input, String text) => find.descendant(
        of: key('board_input_$input'),
        matching: find.text(text),
      );
      expect(count(0, ' · 4'), findsNothing);
      expect(count(1, ' · 3'), findsOneWidget);
      expect(count(2, ' · 0'), findsNothing);
      await tap(tester, key('board_input_1'));
      expect(count(0, ' · 4'), findsOneWidget);
      expect(count(1, ' · 3'), findsNothing);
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

    testLive("the backing's level held as the levels close is one step", (
      tester,
      sound,
    ) async {
      await tap(tester, key('board_levels'));
      final finger = await tester.startGesture(
        tester.getCenter(
          find.byKey(
            const ValueKey((
              'board_tile',
              PlayerSpot(SoundPlayer.backing) as SoundSpot,
            )),
          ),
        ),
        pointer: 5,
      );
      await finger.moveBy(const Offset(0, 40));
      await finger.moveBy(const Offset(0, 40));
      await sound.settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await sound.settle(tester);
      await finger.up();
      await sound.settle(tester);
      final before = sound.backing.state.mix.level;
      clearInteractions(sound.backing);
      await undo(tester, sound);
      verify(() => sound.backing.setLevel(before)).called(1);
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
      // As many as fit a row beside another input's.
      sound.repository.setLaneEffects(
        channel: 1,
        lane: 1,
        effects: [for (var i = 0; i < 7; i++) soundPedal('long $i', 'Tremolo')],
      );
      await tap(tester, trackTile(1));
      await sound.settle(tester);
      expect(key('board_input_1'), findsNothing);
      await tap(tester, find.byKey(const ValueKey(('board_add', 1))));
      await tester.tap(find.byKey(const ValueKey(('board_pedal', 'Echo'))));
      await sound.settle(tester);
      expect(sound.own(1, 1), hasLength(8));
      expect(key('board_input_1'), findsOneWidget);
      expect(pedal('long 0'), findsOneWidget);
      await undo(tester, sound);
      expect(sound.own(1, 1), hasLength(7));
      expect(pedal('long 0'), findsOneWidget);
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
