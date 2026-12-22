@Tags(['screenshots'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_art/instrument_art.dart';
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

  testWidgets('MIDI input (kole9)', (tester) async {
    await tester.runAsync(() async {
      await seedPenInstruments(rig);
      rig
        ..connectDevice('MIDI In', 'MIDI In')
        ..connectDevice('Keyboard', 'Keyboard')
        ..disconnectDevice('Keyboard');
    });
    await pumpInstruments(tester, rig);
    await openEditor(tester, 'midi');
    await shoot(tester, 'midi_input');
  }, skip: !rendersScreenshots);

  testWidgets('computer key mappings (Uv25f)', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    await openEditor(tester, 'keys');
    await shoot(tester, 'key_mappings');
  }, skip: !rendersScreenshots);

  testWidgets('edit computer key mapping (t00H3H)', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    await openEditor(tester, 'keys');
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_mapping_edit_0'))),
    );
    await shoot(tester, 'learn_notes');
  }, skip: !rendersScreenshots);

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

  testWidgets('notes played by buttons', (tester) async {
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
