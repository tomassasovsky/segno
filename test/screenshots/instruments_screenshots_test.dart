@Tags(['screenshots'])
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_art/instrument_art.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart' show MonitorMode;
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/instruments/view/device_editor_page.dart';
import 'package:segno/instruments/view/instruments_page.dart';
import 'package:segno_engine/segno_engine.dart' as le;

import '../helpers/screenshot_fonts.dart';
import '../helpers/text_fit.dart';
import '../instruments/helpers/ableton_presets.dart';
import '../instruments/helpers/instruments_control.dart';
import '../instruments/helpers/instruments_harness.dart';
import '../instruments/helpers/instruments_rig.dart';

void main() {
  late InstrumentsRig rig;

  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
  });

  tearDown(() => rig.dispose());

  /// Decodes every sound's picture off the fake clock, so the dialog's
  /// cards are not empty.
  Future<void> precacheArt(WidgetTester tester) async {
    final context = tester.element(find.byType(InstrumentsView));
    await tester.runAsync(() async {
      for (final sound in rig.instruments.sounds) {
        await precacheImage(
          AssetImage(
            instrumentArtAsset(sound.id),
            package: instrumentArtPackage,
          ),
          context,
        );
      }
    });
    await tester.pumpAndSettle();
  }

  Future<void> shoot(WidgetTester tester, String name) async {
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/instruments_$name.png'),
    );
    await unmount(tester);
  }

  testWidgets('page (board Instruments)', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    await shoot(tester, 'page');
  }, skip: !rendersScreenshots);

  for (final (name, locale, large) in const [
    ('en', Locale('en'), false),
    ('es_large', Locale('es'), true),
  ]) {
    testWidgets('effects that could not be loaded, $name', (tester) async {
      await tester.runAsync(() => seedPenInstruments(rig));
      await pumpInstruments(
        tester,
        rig,
        locale: locale,
        largeText: large,
        effectsFailed: true,
      );
      expect(tester.takeException(), isNull);
      await shoot(tester, 'effects_failed_$name');
    }, skip: !rendersScreenshots);
  }

  testWidgets('add instrument (hSy26)', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    await precacheArt(tester);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_add'))),
    );
    await shoot(tester, 'add_instrument');
  }, skip: !rendersScreenshots);

  testWidgets('unavailable sound (hRKQL)', (tester) async {
    seedUnavailable(rig);
    await pumpInstruments(tester, rig);
    await shoot(tester, 'unavailable_page');
  }, skip: !rendersScreenshots);

  testWidgets('unavailable sound, choose sound (hRKQL)', (tester) async {
    seedUnavailable(rig);
    await pumpInstruments(tester, rig);
    await precacheArt(tester);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_sound'))),
    );
    await shoot(tester, 'unavailable_choose_sound');
  }, skip: !rendersScreenshots);

  testWidgets('live monitoring off (B5PEqI)', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    final keys = rig.settings.confirmed.instruments.first;
    final monitors = rigMonitors(rig);
    await tester.runAsync(() => monitors.setMode(keys.source, MonitorMode.off));
    await pumpInstruments(tester, rig, monitors: monitors);
    await shoot(tester, 'monitoring_off');
  }, skip: !rendersScreenshots);

  /// Opens Played by, then the [played] source's editor there.
  Future<void> openEditor(WidgetTester tester, String played) async {
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_played_by_midi'))),
    );
    await act(
      tester,
      () => tester.tap(
        find.byKey(
          Key(
            played == 'midi'
                ? 'instruments_midi_device'
                : 'instruments_keys_mappings',
          ),
        ),
      ),
    );
  }

  /// The boards' MIDI input: KeyLab 61 from C1 to G6, beside MIDI In.
  Future<void> seedBoardInput({
    List<String> more = const [],
    List<NoteRemap> remaps = const [],
  }) async {
    await rig.settings.add(soundId: 'keys', name: 'Warm pad');
    await rig.settings.add(soundId: 'drums', name: 'Acoustic kit');
    for (final name in ['KeyLab 61', 'MIDI In', ...more]) {
      rig.connectDevice(name, name);
    }
    rig.plug('KeyLab 61');
    await rig.settings.setMidiInput(
      rig.settings.confirmed.instruments.first.id,
      MidiNoteInput(
        enabled: true,
        deviceId: 'KeyLab 61',
        low: 36,
        high: 103,
        remaps: remaps,
      ),
    );
    await rig.tick();
  }

  Future<void> tapKey(WidgetTester tester, String key) =>
      act(tester, () => tester.tap(find.byKey(Key(key))));

  /// Every text of the open popup shows in full.
  Future<void> popupFits(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    expect(
      clippedTexts(tester, within: find.byKey(const Key('instruments_popup'))),
      isEmpty,
    );
  }

  testWidgets('MIDI input (board InstrMidiInput)', (tester) async {
    await tester.runAsync(seedBoardInput);
    await pumpInstruments(tester, rig);
    await openEditor(tester, 'midi');
    await popupFits(tester);
    await shoot(tester, 'midi_input');
  }, skip: !rendersScreenshots);

  testWidgets('computer keys (board InstrKeys)', (tester) async {
    await tester.runAsync(seedBoardInput);
    await pumpInstruments(tester, rig);
    await openEditor(tester, 'keys');
    await popupFits(tester);
    await shoot(tester, 'key_mappings');
  }, skip: !rendersScreenshots);

  testWidgets('computer key (board InstrKeyEdit)', (tester) async {
    await tester.runAsync(seedBoardInput);
    await pumpInstruments(tester, rig);
    await openEditor(tester, 'keys');
    await tapKey(tester, 'instruments_mapping_0');
    await tapKey(tester, 'instruments_key_64');
    await tapKey(tester, 'instruments_key_67');
    await popupFits(tester);
    await shoot(tester, 'key_editor');
  }, skip: !rendersScreenshots);

  for (final (name, locale, large) in const [
    ('en', Locale('en'), false),
    ('es_large', Locale('es'), true),
  ]) {
    testWidgets('Back with unsaved edits, $name', (tester) async {
      // The sheet lies over a page lighter than itself, so its shadow is drawn
      // blurred, as the app draws it, and not as the test's solid block.
      debugDisableShadows = false;
      await tester.runAsync(seedBoardInput);
      await pumpInstruments(tester, rig, locale: locale, largeText: large);
      await openEditor(tester, 'keys');
      await tapKey(tester, 'instruments_mapping_0');
      await tapKey(tester, 'instruments_key_64');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await shoot(tester, 'editor_leave_$name');
      debugDisableShadows = true;
    }, skip: !rendersScreenshots);
  }

  group('popups with more than fits', () {
    const remaps = [
      NoteRemap(trigger: RemapTrigger.note, number: 36, notes: [60]),
      NoteRemap(trigger: RemapTrigger.note, number: 37, notes: [60, 64, 67]),
      NoteRemap(
        trigger: RemapTrigger.controller,
        number: 127,
        channel: 10,
        notes: [61, 63, 66, 68],
      ),
    ];

    testWidgets('devices, in Spanish and large text', (tester) async {
      await tester.runAsync(() async {
        await seedBoardInput(
          more: ['Novation Launchkey Mini MK3 MIDI Port', 'Keyboard'],
          remaps: remaps,
        );
        rig.disconnectDevice('MIDI In');
        await rig.settings.setMidiInput(
          rig.settings.confirmed.instruments.last.id,
          const MidiNoteInput(enabled: true, deviceId: 'KeyLab 61'),
        );
      });
      await pumpInstruments(
        tester,
        rig,
        locale: const Locale('es'),
        largeText: true,
      );
      await openEditor(tester, 'midi');
      // The devices scroll.
      expect(tester.takeException(), isNull);
      expect(await clippedTextsAtScrollEnds(tester), isEmpty);
      await shoot(tester, 'midi_input_es');
    }, skip: !rendersScreenshots);

    testWidgets('remaps', (tester) async {
      await tester.runAsync(() => seedBoardInput(remaps: remaps));
      await pumpInstruments(tester, rig);
      await openEditor(tester, 'midi');
      await tapKey(tester, 'instruments_midi_remapping');
      await popupFits(tester);
      await shoot(tester, 'pad_mappings');
    }, skip: !rendersScreenshots);

    testWidgets('keys scroll', (tester) async {
      await tester.runAsync(() async {
        await seedBoardInput();
        await rig.settings.setComputerKeys(
          rig.settings.confirmed.instruments.first.id,
          ComputerKeys(
            mappings: [
              for (final (i, key)
                  in 'QWERTYUIOPASDFGHJKLZXCVB'.split('').indexed)
                KeyMapping(
                  key: key,
                  notes: [for (var n = 0; n <= i % 8; n++) 49 + 2 * n],
                ),
            ],
          ),
        );
      });
      await pumpInstruments(tester, rig);
      await openEditor(tester, 'keys');
      await shoot(tester, 'key_mappings_scroll');
    }, skip: !rendersScreenshots);

    testWidgets('a full chord on a taken key, in Spanish and large text', (
      tester,
    ) async {
      await tester.runAsync(seedBoardInput);
      await pumpInstruments(
        tester,
        rig,
        locale: const Locale('es'),
        largeText: true,
      );
      await openEditor(tester, 'keys');
      await tapKey(tester, 'instruments_mapping_0');
      for (var note = 61; note < 60 + maxMappingNotes; note++) {
        await tapKey(tester, 'instruments_key_$note');
      }
      await tapKey(tester, 'instruments_mapping_learn');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
      await tester.pumpAndSettle();
      // The chips scroll.
      expect(tester.takeException(), isNull);
      expect(await clippedTextsAtScrollEnds(tester), isEmpty);
      await shoot(tester, 'key_editor_es');
    }, skip: !rendersScreenshots);

    testWidgets('a new pad, learning', (tester) async {
      await tester.runAsync(seedBoardInput);
      await pumpInstruments(tester, rig);
      await openEditor(tester, 'midi');
      await tapKey(tester, 'instruments_midi_remapping');
      await tapKey(tester, 'instruments_mapping_add');
      await tapKey(tester, 'instruments_mapping_learn');
      await popupFits(tester);
      await shoot(tester, 'pad_learning');
    }, skip: !rendersScreenshots);
  });

  Future<void> shootControls(
    WidgetTester tester,
    String name, {
    bool assigned = false,
    String? tap,
  }) async {
    late final InstrumentsControl control;
    await tester.runAsync(() async {
      await seedPenInstruments(rig);
      control = InstrumentsControl(rig);
      await control.load();
      if (!assigned) return;
      final keys = rig.settings.confirmed.instruments.first.id;
      await control.cubit.setPedalSetup(
        const PedalSetup()
            .withCustom(
              PedalButton.track1,
              bank: 0,
              pair: ControlGesturePair(
                press: InstrumentNoteAction(
                  instrument: keys,
                  notes: const [60, 64, 67],
                  hold: InstrumentHold.held,
                ),
              ),
            )
            .withCustom(
              PedalButton.track2,
              bank: 0,
              pair: ControlGesturePair(
                press: InstrumentSustainAction(
                  instrument: keys,
                  hold: InstrumentHold.latch,
                ),
              ),
            ),
      );
    });
    await pumpInstruments(tester, rig, control: control.cubit);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_pedals'))),
    );
    if (tap != null) await act(tester, () => tester.tap(find.byKey(Key(tap))));
    await shoot(tester, name);
    await tester.runAsync(control.close);
  }

  testWidgets('played by (board InstrControls)', (tester) async {
    await shootControls(tester, 'pedals_controls');
  }, skip: !rendersScreenshots);

  testWidgets('pedals and controls, assigned', (tester) async {
    await shootControls(tester, 'pedals_controls_assigned', assigned: true);
  }, skip: !rendersScreenshots);

  testWidgets('notes the pedals play (board InstrPedalNotes)', (tester) async {
    await shootControls(
      tester,
      'button_notes',
      tap: 'instruments_button_notes',
    );
  }, skip: !rendersScreenshots);

  // Setup › Appearance › Text size › Large (SEG-229): the page and the
  // instrument editor show every text in full on the console's 1920 x 1080.
  group('large text', () {
    Future<void> fits(WidgetTester tester) async {
      expect(tester.takeException(), isNull);
      expect(await clippedTextsAtScrollEnds(tester), isEmpty);
    }

    testWidgets('page', (tester) async {
      await tester.runAsync(() => seedPenInstruments(rig));
      await pumpInstruments(tester, rig, largeText: true);
      await fits(tester);
      await shoot(tester, 'page_large');
    }, skip: !rendersScreenshots);

    testWidgets('the Drift editor', (tester) async {
      await tester.runAsync(() async {
        final sound = driftSoundOf(
          rig.instruments.parametersOfDevice('Drift'),
          bassPresets[2],
        );
        await rig.settings.addAbletonPreset(sound: sound, name: 'Synth bass');
        await rig.tick();
      });
      await pumpInstruments(tester, rig, largeText: true);
      await act(
        tester,
        () => tester.tap(find.byKey(const Key('instruments_edit_sound'))),
      );
      expect(find.byType(DeviceEditorPage), findsOneWidget);
      await fits(tester);
      await shoot(tester, 'drift_editor_large');
    }, skip: !rendersScreenshots);
  });

  testWidgets('appliance, no computer keys', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig, appliance: true);
    await shoot(tester, 'appliance');
  }, skip: !rendersScreenshots);

  testWidgets('every silent reason, in order', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    final keys = rig.settings.confirmed.instruments.first;
    final monitors = rigMonitors(rig);
    await tester.runAsync(
      () => monitors.setMode(keys.source, MonitorMode.auto),
    );
    await pumpInstruments(tester, rig, monitors: monitors);
    rig.unplugAll();
    rig.engine.noteResult = le.EngineResult.notRunning;
    await act(tester, () async {
      await tester.tap(find.byKey(const Key('instruments_key_60')));
      await rig.tick();
    });
    await shoot(tester, 'silent_reasons');
  }, skip: !rendersScreenshots);
}
