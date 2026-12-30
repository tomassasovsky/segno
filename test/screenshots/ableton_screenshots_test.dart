@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/screenshot_fonts.dart';
import '../instruments/helpers/ableton_presets.dart';
import '../instruments/helpers/instruments_harness.dart';
import '../instruments/helpers/instruments_rig.dart';

/// Pen 54's Glass Sub: the values its editor cards draw, invented for the
/// pen, over the fixtures' quarter-way values for the rest.
AbletonSound penGlassSub(List<AbletonParameter> parameters) {
  final base = driftSoundOf(parameters, bassPresets[2]);
  return AbletonSound(
    device: 'Drift',
    presetName: 'Glass Sub',
    values: {
      ...base.values,
      'Oscillator1_Type': 4,
      'Oscillator1_Shape': 0.4,
      'Oscillator1_ShapeMod': 0.2,
      'Oscillator1_ShapeModSource': 0,
      'Oscillator1_Transpose': 0,
      'Oscillator2_Type': 4,
      'Oscillator2_Detune': 0.07,
      'Oscillator2_Transpose': -1,
      'PitchModulation_Source1': 2,
      'PitchModulation_Amount1': 0,
      'PitchModulation_Source2': 1,
      'PitchModulation_Amount2': 0,
      'Mixer_OscillatorOn1': 1,
      'Mixer_OscillatorGain1': 1,
      'Mixer_OscillatorOn2': 1,
      'Mixer_OscillatorGain2': 0.501187,
      'Mixer_NoiseOn': 0,
      'Mixer_NoiseLevel': 0,
      'Filter_OscillatorThrough1': 1,
      'Filter_OscillatorThrough2': 1,
      'Filter_NoiseThrough': 1,
      'Filter_Type': 0,
      'Filter_Frequency': 1800,
      'Filter_Resonance': 0.18,
      'Filter_Tracking': 0.5,
      'Filter_HiPassFrequency': 10,
      'Filter_ModSource1': 1,
      'Filter_ModAmount1': 0.45,
      'Filter_ModSource2': 4,
      'Filter_ModAmount2': 0.2,
      'Envelope1_Attack': 0.001,
      'Envelope1_Decay': 0.6,
      'Envelope1_Sustain': 0.7,
      'Envelope1_Release': 0.18,
      'Global_Envelope2Mode': 0,
      'Envelope2_Attack': 0,
      'Envelope2_Decay': 0.42,
      'Envelope2_Sustain': 0,
      'Envelope2_Release': 0.2,
      'CyclingEnvelope_Mode': 0,
      'CyclingEnvelope_Rate': 2,
      'CyclingEnvelope_Ratio': 1,
      'CyclingEnvelope_Time': 1,
      'CyclingEnvelope_SyncedRate': 8,
      'CyclingEnvelope_MidPoint': 0.5,
      'CyclingEnvelope_Hold': 0,
      'Lfo_Mode': 0,
      'Lfo_Shape': 0,
      'Lfo_Amount': 0.6,
      'Lfo_Retrigger': 0,
      'Lfo_Rate': 0.8,
      'Lfo_Ratio': 1,
      'Lfo_Time': 1,
      'Lfo_SyncedRate': 8,
      'Lfo_ModSource': 5,
      'Lfo_ModAmount': 0.3,
      'ModulationMatrix_Source1': 4,
      'ModulationMatrix_Target1': 6,
      'ModulationMatrix_Amount1': 0.25,
      'ModulationMatrix_Source2': 2,
      'ModulationMatrix_Target2': 2,
      'ModulationMatrix_Amount2': 0.15,
      'ModulationMatrix_Source3': 0,
      'ModulationMatrix_Target3': 0,
      'ModulationMatrix_Amount3': 0,
      'Global_VoiceMode': 1,
      'Global_VoiceCount': 2,
      'Global_Glide': 0.04,
      'Global_Legato': 1,
      'Global_MonoVoiceDepth': 0.35,
      'Global_StereoVoiceDepth': 0.5,
      'Global_UnisonVoiceDepth': 0.5,
      'Global_DriftDepth': 0.2,
      'Global_Transpose': 0,
      'Global_PitchBendRange': 2,
      'Global_Volume': 0.7,
      'Global_VolVelMod': 0.5,
      'Global_ResetOscillatorPhase': 0,
      'Global_HiQuality': 1,
    },
  );
}

void main() {
  late InstrumentsRig rig;
  StreamController<List<DrivePresets>>? drives;
  AbletonLibraryRepository? library;
  Completer<void>? driveRead;

  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
  });

  tearDown(() async {
    driveRead?.complete();
    driveRead = null;
    await library?.dispose();
    library = null;
    if (drives?.hasListener ?? false) await drives!.close();
    drives = null;
    await rig.dispose();
  });

  Future<void> shoot(WidgetTester tester, String name) async {
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/ableton_$name.png'),
    );
    await unmount(tester);
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.pumpAndSettle();
    await act(tester, () => tester.tap(find.byKey(Key(key))));
  }

  /// Lists [presets]; with [scanning] the drive's read never ends.
  Future<void> listPresets(
    WidgetTester tester,
    List<FixturePreset> presets, {
    bool scanning = false,
  }) => tester.runAsync(() async {
    final feed = drives = StreamController<List<DrivePresets>>();
    if (scanning) driveRead = Completer<void>();
    final repository = library = fixtureLibrary(
      rig.instruments.parametersOfDevice('Drift'),
      presets,
      drives: feed.stream,
      held: {if (scanning) stageKit.path: driveRead!},
    );
    feed.add([stageKit]);
    do {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    } while (scanning
        ? repository.library.devices.isEmpty
        : repository.library.scanning);
  });

  /// Pen 54's instruments: Synth bass playing Glass Sub from a USB
  /// controller on channel 1 and the computer keys, and an Acoustic kit.
  Future<void> seedDrift(WidgetTester tester) => tester.runAsync(() async {
    await rig.settings.addAbletonPreset(
      sound: penGlassSub(rig.instruments.parametersOfDevice('Drift')),
      name: 'Synth bass',
    );
    await rig.settings.add(soundId: 'drums', name: 'Acoustic kit');
    final bass = rig.settings.confirmed.instruments.first.id;
    rig.plug('USB controller');
    await rig.settings.setMidiInput(
      bass,
      const MidiNoteInput(
        enabled: true,
        deviceId: 'USB controller',
        channel: 1,
      ),
    );
    await rig.settings.setComputerKeys(bass, const ComputerKeys(enabled: true));
    await rig.tick();
  });

  Future<void> openAbleton(WidgetTester tester) async {
    await pumpInstruments(tester, rig, ableton: library);
    await tapKey(tester, 'instruments_add');
    await tapKey(tester, 'instruments_family_ableton');
  }

  testWidgets('1a Ableton devices, looking for presets', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    // The drive's three are not read yet: three more on Internal make
    // the pen's count.
    await listPresets(tester, penLibrary(morePlucks: 3), scanning: true);
    await openAbleton(tester);
    await shoot(tester, 'devices_scanning');
  }, skip: !rendersScreenshots);

  testWidgets('1b Ableton presets, Glass Sub picked', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await listPresets(tester, penLibrary());
    await openAbleton(tester);
    await tapKey(tester, 'ableton_device_Drift');
    await tapKey(tester, 'ableton_folder_Bass');
    await tapKey(tester, 'ableton_preset_/presets/Bass/Glass Sub.adv');
    await shoot(tester, 'presets');
  }, skip: !rendersScreenshots);

  testWidgets('1c Instrument racks, Glass Room picked', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await listPresets(tester, [
      ...penLibrary().where((p) => p.device != 'InstrumentGroupDevice'),
      ...rackPresets,
    ]);
    await openAbleton(tester);
    await tapKey(tester, 'ableton_device_InstrumentGroupDevice');
    await tapKey(tester, 'ableton_folder_Pads');
    await tapKey(tester, 'ableton_preset_/presets/Pads/Glass Room.adg');
    await shoot(tester, 'racks');
  }, skip: !rendersScreenshots);

  testWidgets('1d Drum racks, Dust Kit picked', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await listPresets(tester, [...penLibrary(), ...drumRackPresets]);
    await openAbleton(tester);
    await tapKey(tester, 'ableton_device_DrumGroupDevice');
    await tapKey(tester, 'ableton_folder_Kits');
    await tapKey(tester, 'ableton_preset_/presets/Kits/Dust Kit.adg');
    await shoot(tester, 'drum_racks');
  }, skip: !rendersScreenshots);

  testWidgets('3c Instruments, a drum rack', (tester) async {
    await listPresets(tester, drumRackPresets);
    await tester.runAsync(() async {
      final kit = library!.library.byDevice('DrumGroupDevice')!;
      await rig.settings.addAbletonPreset(
        sound: kit.folders.single.presets[1].sound!,
        name: 'Dust Kit',
      );
      await rig.tick();
    });
    await pumpInstruments(tester, rig);
    await shoot(tester, 'drum_rack_instrument');
  }, skip: !rendersScreenshots);

  testWidgets('3b Instruments, a Tension instrument', (tester) async {
    await tester.runAsync(() async {
      await rig.settings.addAbletonPreset(
        sound: AbletonSound(
          device: 'StringStudio',
          presetName: 'Nylon Pluck',
          values: {
            for (final p in rig.instruments.parametersOfDevice('StringStudio'))
              p.name: p.min,
          },
        ),
        name: 'Nylon Pluck',
      );
      await rig.tick();
    });
    await pumpInstruments(tester, rig);
    await shoot(tester, 'tension_instrument');
  }, skip: !rendersScreenshots);

  testWidgets('2 no Ableton presets', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await listPresets(tester, const []);
    await openAbleton(tester);
    await shoot(tester, 'no_presets');
  }, skip: !rendersScreenshots);

  testWidgets('3 Instruments, a Drift instrument', (tester) async {
    await seedDrift(tester);
    await pumpInstruments(tester, rig);
    await shoot(tester, 'drift_instrument');
  }, skip: !rendersScreenshots);

  for (final (card, tab) in const [
    ('4', 'main'),
    ('4a', 'oscillators'),
    ('4b', 'mixer'),
    ('4c', 'filter'),
    ('4d', 'envelopes'),
    ('4e', 'lfo'),
    ('4f', 'modMatrix'),
    ('4g', 'voice'),
  ]) {
    testWidgets('$card Drift editor, $tab', (tester) async {
      await seedDrift(tester);
      await pumpInstruments(tester, rig);
      await tapKey(tester, 'instruments_edit_sound');
      await tapKey(tester, 'editor_tab_$tab');
      await shoot(tester, 'editor_$tab');
    }, skip: !rendersScreenshots);
  }

  for (final tab in const ['mallet', 'fork', 'damperPickup', 'voice']) {
    testWidgets('6 Electric editor, $tab', (tester) async {
      await tester.runAsync(() async {
        await rig.settings.addAbletonPreset(
          sound: AbletonSound(
            device: 'LoungeLizard',
            presetName: 'Soft Tines',
            values: {
              for (final (i, p)
                  in rig.instruments.parametersOfDevice('LoungeLizard').indexed)
                p.name: p.settle(p.min + (p.max - p.min) * (0.3 + i % 5 / 10)),
              'Polyphony': 14,
              'KeyboardTranspose': 12,
              'KeyboardFineTune': 0.5,
              'KeyboardStretch': 0.5,
              'PitchBendRange': 1 / 6,
            },
          ),
          name: 'Electric piano',
        );
        await rig.tick();
      });
      await pumpInstruments(tester, rig);
      await tapKey(tester, 'instruments_edit_sound');
      await tapKey(tester, 'editor_tab_$tab');
      await shoot(tester, 'editor_electric_$tab');
    }, skip: !rendersScreenshots);
  }

  for (final (device, name, tabs) in const [
    (
      'Operator',
      'operator',
      ['oscillators', 'envelopes', 'filter', 'lfo', 'voice', 'drawnWave'],
    ),
    (
      'InstrumentMeld',
      'meld',
      ['oscillators', 'filters', 'envelopes', 'lfos', 'voice', 'modulation'],
    ),
    (
      'UltraAnalog',
      'analog',
      ['oscillators', 'filters', 'envelopes', 'lfos', 'voice'],
    ),
    (
      'StringStudio',
      'tension',
      ['exciter', 'string', 'filter', 'body', 'voice'],
    ),
    (
      'Collision',
      'collision',
      ['exciters', 'resonator1', 'resonator2', 'lfos', 'voice'],
    ),
    (
      'InstrumentVector',
      'wavetable',
      ['oscillators', 'filters', 'envelopes', 'lfos', 'voice', 'modulation'],
    ),
    (
      'OriginalSimpler',
      'simpler',
      ['sample', 'volume', 'filter', 'pitch', 'lfo', 'voice'],
    ),
    ('InstrumentImpulse', 'impulse', ['slots', 'global']),
    ('DrumCell', 'drum_sampler', ['sample', 'filter']),
    (
      'MultiSampler',
      'sampler',
      ['sample', 'filter', 'pitch', 'lfo', 'modulation'],
    ),
  ]) {
    for (final tab in tabs) {
      testWidgets('7 $name editor, $tab', (tester) async {
        await tester.runAsync(() async {
          await rig.settings.addAbletonPreset(
            sound: editorSound(
              device,
              rig.instruments.parametersOfDevice(device),
            ),
            name: 'Night Garden',
          );
          await rig.tick();
        });
        await pumpInstruments(tester, rig);
        await tapKey(tester, 'instruments_edit_sound');
        await tapKey(tester, 'editor_tab_$tab');
        await shoot(tester, 'editor_${name}_$tab');
      }, skip: !rendersScreenshots);
    }
  }

  for (final (device, name, tabs) in const [
    (
      'Operator',
      'operator',
      ['oscillators', 'envelopes', 'filter', 'lfo', 'voice'],
    ),
    ('InstrumentMeld', 'meld', ['oscillators', 'envelopes', 'lfos', 'voice']),
    ('StringStudio', 'tension', ['exciter', 'string', 'filter', 'voice']),
    ('Collision', 'collision', ['exciters', 'resonator1', 'lfos', 'voice']),
    (
      'UltraAnalog',
      'analog',
      ['oscillators', 'filters', 'envelopes', 'lfos', 'voice'],
    ),
    (
      'InstrumentVector',
      'wavetable',
      ['oscillators', 'filters', 'envelopes', 'lfos'],
    ),
    (
      'OriginalSimpler',
      'simpler',
      ['sample', 'volume', 'filter', 'pitch', 'lfo', 'voice'],
    ),
    ('MultiSampler', 'sampler', ['pitch', 'lfo']),
  ]) {
    for (final (tab, end) in [
      for (final tab in tabs) ...[(tab, false), (tab, true)],
    ]) {
      final shot = end ? '${tab}_more_end' : '${tab}_more';
      testWidgets('8 $name editor, $shot', (tester) async {
        await tester.runAsync(() async {
          await rig.settings.addAbletonPreset(
            sound: editorSound(
              device,
              rig.instruments.parametersOfDevice(device),
            ),
            name: 'Night Garden',
          );
          await rig.tick();
        });
        await pumpInstruments(tester, rig);
        await tapKey(tester, 'instruments_edit_sound');
        await tapKey(tester, 'editor_tab_$tab');
        await tapKey(tester, 'editor_more');
        if (end) {
          final scroll = tester
              .state<ScrollableState>(find.byType(Scrollable).last)
              .position;
          scroll.jumpTo(scroll.maxScrollExtent);
          await tester.pump();
        }
        await shoot(tester, 'editor_${name}_$shot');
      }, skip: !rendersScreenshots);
    }
  }

  for (final (device, shot, taps) in const [
    (
      'Operator',
      'operator_drawnWave_unheard',
      ['editor_tab_drawnWave', 'editor_wave_B'],
    ),
    (
      'InstrumentMeld',
      'meld_modulation_source',
      ['editor_tab_modulation', 'editor_mod_source_lfo1A'],
    ),
    (
      'InstrumentMeld',
      'meld_modulation_add',
      ['editor_tab_modulation', 'editor_mod_source_random', 'editor_mod_add'],
    ),
    (
      'InstrumentVector',
      'wavetable_modulation_source',
      ['editor_tab_modulation', 'editor_mod_source_env2'],
    ),
    (
      'InstrumentMeld',
      'meld_modulation_none',
      [
        'editor_tab_modulation',
        'editor_mod_page_engineB',
        'editor_mod_source_modEnvA',
      ],
    ),
    (
      'InstrumentImpulse',
      'impulse_slot_8',
      ['editor_tab_slots', 'editor_slot_7'],
    ),
    (
      'MultiSampler',
      'sampler_modulation_source',
      ['editor_tab_modulation', 'editor_mod_source_lfo2'],
    ),
  ]) {
    testWidgets('9 $shot', (tester) async {
      await tester.runAsync(() async {
        await rig.settings.addAbletonPreset(
          sound: editorSound(
            device,
            rig.instruments.parametersOfDevice(device),
          ),
          name: 'Night Garden',
        );
        await rig.tick();
      });
      await pumpInstruments(tester, rig);
      await tapKey(tester, 'instruments_edit_sound');
      for (final tap in taps) {
        await tapKey(tester, tap);
      }
      await shoot(tester, 'editor_$shot');
    }, skip: !rendersScreenshots);
  }

  testWidgets('5 Drift editor, a filter control turned', (tester) async {
    await seedDrift(tester);
    await pumpInstruments(tester, rig);
    await tapKey(tester, 'instruments_edit_sound');
    await tapKey(tester, 'editor_tab_filter');
    final gesture = await tester.startGesture(
      tester.getCenter(
        find.byKey(const Key('editor_control_Filter_Frequency')),
      ),
    );
    await gesture.moveBy(const Offset(12, 0));
    await gesture.moveBy(const Offset(24, 0));
    await tester.pump();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/ableton_editor_turned.png'),
    );
    await act(tester, gesture.up);
    await unmount(tester);
  }, skip: !rendersScreenshots);

  testWidgets('5b Drift editor, an envelope point dragged', (tester) async {
    await seedDrift(tester);
    await pumpInstruments(tester, rig);
    await tapKey(tester, 'instruments_edit_sound');
    await tapKey(tester, 'editor_tab_envelopes');
    final picture = tester.getRect(find.byKey(const Key('editor_picture')));
    // The release point sits on the baseline, right of the sustain.
    final gesture = await tester.startGesture(
      Offset(picture.left + picture.width * 0.7, picture.bottom - 48),
    );
    await gesture.moveBy(const Offset(20, 0));
    await tester.pump();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/ableton_editor_envelope.png'),
    );
    await act(tester, gesture.up);
    await unmount(tester);
  }, skip: !rendersScreenshots);
}
