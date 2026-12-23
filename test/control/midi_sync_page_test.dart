import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/view/midi_sync/midi_sync_page.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:settings_repository/settings_repository.dart';

import '../helpers/text_fit.dart';
import 'midi_sync_harness.dart';

void main() {
  setUpAll(loadBundledFonts);

  late MidiSyncHarness harness;
  setUp(() => harness = MidiSyncHarness());

  Finder switchOf(String key) => find.descendant(
    of: find.byKey(Key(key)),
    matching: find.byType(SetupSwitch),
  );
  bool isOn(WidgetTester tester, String key) =>
      tester.widget<SetupSwitch>(switchOf(key)).on;
  bool isOpen(WidgetTester tester, String key) =>
      tester.widget<SetupSwitch>(switchOf(key)).onChanged != null;
  LoopSlider slider(WidgetTester tester, String id) =>
      tester.widget(find.byKey(Key('midi_sync_offset_$id')));
  Future<void> toggle(WidgetTester tester, String key) async {
    await tester.tap(switchOf(key));
    await tester.pumpAndSettle();
  }

  Finder card(String id, String text) => find.descendant(
    of: find.byKey(Key('midi_sync_output_$id')),
    matching: find.text(text),
  );

  void focusSlider(WidgetTester tester, String id) => Focus.of(
    tester.element(
      find
          .descendant(
            of: find.byKey(Key('midi_sync_offset_$id')),
            matching: find.byType(GestureDetector),
          )
          .first,
    ),
  ).requestFocus();

  testWidgets('Segno sets the tempo, and nothing is sent yet', (tester) async {
    await harness.pump(tester);
    expect(find.text('Segno sets the tempo'), findsOneWidget);
    expect(find.text('120'), findsOneWidget);
    expect(isOn(tester, 'midi_sync_clock_drums'), isFalse);
    expect(isOpen(tester, 'midi_sync_play_drums'), isFalse);
    expect(slider(tester, 'drums').enabled, isFalse);
  });

  testWidgets('Clock opens Play/Stop and the offset, and is saved', (
    tester,
  ) async {
    await harness.pump(tester);
    await toggle(tester, 'midi_sync_clock_drums');
    expect(isOn(tester, 'midi_sync_clock_drums'), isTrue);
    expect(slider(tester, 'drums').enabled, isTrue);
    await toggle(tester, 'midi_sync_play_drums');
    expect(
      (await harness.settings.loadMidiSync()).outputs['drums'],
      const MidiSyncOutput(name: 'Drum machine', clock: true, playStop: true),
    );
  });

  testWidgets('an offset is set by touch, and Set to 0 takes it back', (
    tester,
  ) async {
    await harness.pump(tester);
    await toggle(tester, 'midi_sync_clock_drums');
    final box = tester.getRect(find.byKey(const Key('midi_sync_offset_drums')));
    await tester.tapAt(Offset(box.left + box.width * 0.15, box.center.dy));
    await tester.pumpAndSettle();
    expect(find.text('\u22127 ms'), findsOneWidget);
    expect(harness.cubit.state.offsetDraft, isNull);
    expect(
      (await harness.settings.loadMidiSync()).outputs['drums']!.offsetMs,
      -7,
    );
    await harness.tap(tester, 'midi_sync_offset_reset_drums');
    expect(harness.cubit.state.outputOf('drums')!.offsetMs, 0);
  });

  testWidgets('an encoder turn is a draft: a press saves it, Back drops it', (
    tester,
  ) async {
    await harness.pump(tester);
    await toggle(tester, 'midi_sync_clock_drums');
    focusSlider(tester, 'drums');
    await tester.pump();
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    int saved() => harness.cubit.state.settings.outputs['drums']!.offsetMs;
    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.arrowRight);
    expect(find.text('+2 ms'), findsOneWidget);
    expect(saved(), 0);
    await press(LogicalKeyboardKey.escape);
    expect(find.text('+2 ms'), findsNothing);
    expect(find.byType(MidiSyncPage), findsOneWidget);

    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.arrowRight);
    await press(LogicalKeyboardKey.enter);
    expect(saved(), 1);
  });

  testWidgets('touching something else ends an encoder edit', (tester) async {
    await harness.pump(tester);
    await toggle(tester, 'midi_sync_clock_drums');
    focusSlider(tester, 'drums');
    await tester.pump();
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.arrowRight);
    await harness.tap(tester, 'midi_sync_offset_reset_drums');
    expect(find.text('+1 ms'), findsNothing);
    await press(LogicalKeyboardKey.enter);
    expect(harness.cubit.state.outputOf('drums')!.offsetMs, 0);
    expect(harness.cubit.state.offsetDraft, isNull);
  });

  testWidgets('an encoder edit stays open when another output is unplugged', (
    tester,
  ) async {
    await harness.pump(tester);
    await toggle(tester, 'midi_sync_clock_drums');
    focusSlider(tester, 'drums');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await harness.plug(tester, const [drumsPort]);
    expect(find.byKey(const Key('midi_sync_output_$dinId')), findsNothing);
    expect(find.text('+1 ms'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(harness.cubit.state.settings.outputs['drums']!.offsetMs, 1);
  });

  testWidgets('an offset still being turned goes with the page', (
    tester,
  ) async {
    await harness.pump(tester);
    await toggle(tester, 'midi_sync_clock_drums');
    harness.cubit.turnOffset('drums', 3);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(harness.cubit.state.offsetDraft, isNull);
  });

  testWidgets('MIDI Thru pauses the clock on MIDI Out and keeps its settings', (
    tester,
  ) async {
    await harness.pump(
      tester,
      saved: const MidiSyncSettings(
        outputs: {
          dinId: MidiSyncOutput(
            name: 'MIDI Out',
            clock: true,
            playStop: true,
            offsetMs: -7,
          ),
        },
      ),
    );
    await harness.tap(tester, 'midi_sync_thru');
    expect(find.text('MIDI In → MIDI Out'), findsOneWidget);
    expect(find.textContaining('is paused meanwhile'), findsOneWidget);
    expect(isOn(tester, 'midi_sync_clock_$dinId'), isTrue);
    expect(isOpen(tester, 'midi_sync_clock_$dinId'), isFalse);
    expect(slider(tester, dinId).enabled, isFalse);
    expect(find.text('\u22127 ms'), findsOneWidget);
    expect(isOpen(tester, 'midi_sync_clock_drums'), isTrue);
  });

  testWidgets('without the DIN socket there is no Thru; an output that is away '
      'keeps its card', (tester) async {
    await harness.pump(
      tester,
      outputs: const [],
      saved: const MidiSyncSettings(
        outputs: {'drums': MidiSyncOutput(name: 'Drum machine', clock: true)},
      ),
    );
    expect(find.byKey(const Key('midi_sync_thru')), findsNothing);
    expect(card('drums', 'Drum machine'), findsOneWidget);
    expect(card('drums', 'Disconnected'), findsOneWidget);
    expect(isOn(tester, 'midi_sync_clock_drums'), isTrue);
  });

  testWidgets('an output that would not open says nothing is sent', (
    tester,
  ) async {
    await harness.pump(tester, openResult: -1);
    expect(card(dinId, 'Connected'), findsOneWidget);
    expect(card('drums', 'Connected'), findsOneWidget);
    await toggle(tester, 'midi_sync_clock_drums');
    expect(card('drums', 'Connected'), findsNothing);
    expect(find.textContaining('Nothing is sent'), findsOneWidget);
    await harness.tap(tester, 'midi_sync_thru');
    expect(find.textContaining('Nothing is sent'), findsNWidgets(2));
  });

  testWidgets('no output, and a mode that sends no clock, are said', (
    tester,
  ) async {
    await harness.pump(
      tester,
      outputs: const [],
      transport: const TransportState(looperMode: LooperMode.song),
    );
    expect(find.byKey(const Key('midi_sync_no_outputs')), findsOneWidget);
    expect(find.textContaining("don't send a clock"), findsOneWidget);
    expect(find.text('not set'), findsOneWidget);
  });

  testWidgets('a change that is not saved leaves the switch as it was', (
    tester,
  ) async {
    await harness.pump(tester);
    harness.store.failNextWrite = true;
    await toggle(tester, 'midi_sync_clock_drums');
    expect(isOn(tester, 'midi_sync_clock_drums'), isFalse);
    expect(harness.notice?.name, 'saveFailed');
  });

  group("another device's tempo", () {
    TransportState transport(ClockState state) => TransportState(
      tempoBpm: 124,
      tempoSource: TempoSource.external,
      clock: ClockStatus(state: state, bpm: 124),
    );

    testWidgets('a device is chosen, and Segno again', (tester) async {
      await harness.pump(tester);
      expect(find.byKey(const Key('midi_sync_follow')), findsNothing);
      await harness.tap(tester, 'midi_sync_source_drums');
      expect(find.text('Drum machine sets the tempo'), findsOneWidget);
      expect(find.byKey(const Key('midi_sync_tempo')), findsNothing);
      expect(
        (await harness.settings.loadMidiSync()).source,
        followsDrums.source,
      );
      await harness.tap(tester, 'midi_sync_source_segno');
      expect(find.text('Segno sets the tempo'), findsOneWidget);
      expect((await harness.settings.loadMidiSync()).source, isNull);
    });

    testWidgets('its Play and Stop, and what a loss does, are chosen', (
      tester,
    ) async {
      await harness.pump(tester, saved: followsDrums);
      await harness.tap(tester, 'midi_sync_follow');
      await tester.ensureVisible(find.byKey(const Key('midi_sync_loss_stop')));
      await harness.tap(tester, 'midi_sync_loss_stop');
      final saved = await harness.settings.loadMidiSync();
      expect(saved.followTransport, isTrue);
      expect(saved.stopLoopsOnLoss, isTrue);
    });

    testWidgets('what its clock does is said', (tester) async {
      await harness.pump(
        tester,
        saved: followsDrums,
        transport: transport(ClockState.synced),
      );
      await harness.clock(tester, le.ClockState.waiting);
      expect(find.textContaining('Waiting for its clock'), findsOneWidget);
      await harness.clock(tester, le.ClockState.waiting, outOfRange: true);
      expect(find.textContaining('outside 30 to 300 BPM'), findsOneWidget);
      await harness.clock(tester, le.ClockState.synced, bpm: 124);
      expect(find.textContaining('change it on that device'), findsOneWidget);
      await harness.clock(
        tester,
        le.ClockState.synced,
        bpm: 131.5,
        tempoHeld: true,
      );
      expect(find.textContaining('It is at 131.50 BPM'), findsOneWidget);
      expect(find.text('124'), findsOneWidget);
      await harness.clock(tester, le.ClockState.lost, losses: 1);
      expect(find.textContaining('keep the last tempo'), findsOneWidget);
      await harness.cubit.setStopLoopsOnLoss(on: true);
      await tester.pumpAndSettle();
      expect(find.textContaining('so the loops stopped'), findsOneWidget);
    });

    testWidgets('one that is away stays chosen, and Segno is offered', (
      tester,
    ) async {
      await harness.pump(tester, saved: followsDrums, inputs: const []);
      expect(find.textContaining('choose Segno below'), findsOneWidget);
      await harness.tap(tester, 'midi_sync_source_segno');
      expect(find.text('Segno sets the tempo'), findsOneWidget);
    });

    for (final (name, tracks, countingIn) in const [
      ('records', [Track(state: TrackState.recording)], false),
      ('is armed', [Track(pending: true)], false),
      ('counts in', [Track()], true),
    ]) {
      testWidgets('it cannot be chosen while a track $name', (tester) async {
        await harness.pump(
          tester,
          tracks: tracks,
          transport: TransportState(countingIn: countingIn),
        );
        expect(find.textContaining('End the recording first'), findsOneWidget);
        await harness.tap(tester, 'midi_sync_source_drums');
        expect(harness.cubit.state.settings.source, isNull);
      });
    }

    testWidgets('its clock is passed on without offsets, also in Song mode, '
        'and never to itself', (tester) async {
      await harness.pump(
        tester,
        saved: followsDrums.copyWith(
          outputs: const {
            dinId: MidiSyncOutput(name: 'MIDI Out', clock: true, offsetMs: 3),
            'drums': MidiSyncOutput(name: 'Drum machine', clock: true),
          },
        ),
        transport: const TransportState(looperMode: LooperMode.song),
      );
      expect(find.textContaining('is passed on'), findsOneWidget);
      expect(find.textContaining("don't send a clock"), findsNothing);
      expect(isOpen(tester, 'midi_sync_clock_$dinId'), isTrue);
      expect(slider(tester, dinId).enabled, isFalse);
      expect(isOpen(tester, 'midi_sync_clock_drums'), isFalse);
      expect(find.textContaining('nothing is sent to it'), findsOneWidget);
    });

    for (final (language, large, state) in [
      for (final language in ['en', 'es'])
        for (final large in [false, true])
          for (final state in ['waiting', 'held', 'lost', 'range'])
            (language, large, state),
    ]) {
      testWidgets('every word fits in $language, large text $large, $state', (
        tester,
      ) async {
        await harness.pump(
          tester,
          locale: Locale(language),
          largeText: large,
          saved: followsDrums.copyWith(
            thru: true,
            stopLoopsOnLoss: true,
            outputs: const {
              'drums': MidiSyncOutput(name: 'Drum machine', clock: true),
            },
          ),
          tracks: [Track(pending: state == 'held')],
        );
        await harness.clock(
          tester,
          switch (state) {
            'held' => le.ClockState.synced,
            'lost' => le.ClockState.lost,
            _ => le.ClockState.waiting,
          },
          bpm: 119.97,
          tempoHeld: state == 'held',
          outOfRange: state == 'range',
        );
        expect(tester.takeException(), isNull);
        // The left column scrolls.
        expect(await clippedTextsAtScrollEnds(tester), isEmpty);
      });
    }
  });

  for (final (language, large, blocked) in const [
    ('en', false, false),
    ('es', false, true),
    ('en', true, true),
    ('es', true, false),
    ('es', true, true),
  ]) {
    testWidgets('every word fits in $language, large text $large, output '
        'blocked $blocked', (tester) async {
      await harness.pump(
        tester,
        locale: Locale(language),
        largeText: large,
        saved: const MidiSyncSettings(
          thru: true,
          outputs: {'drums': MidiSyncOutput(name: 'Drum machine', clock: true)},
        ),
        openResult: blocked ? -1 : 0,
      );
      expect(tester.takeException(), isNull);
      expect(clippedTexts(tester), isEmpty);
      expect(await clippedTextsAtScrollEnds(tester), isEmpty);
    });
  }
}
