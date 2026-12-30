import 'package:ableton_preset/ableton_preset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/device_editor_layouts.dart';
import 'package:segno/instruments/view/simpler_editor_layout.dart';
import 'package:segno/l10n/gen/app_localizations_en.dart';
import 'package:segno/l10n/gen/app_localizations_es.dart';

import '../helpers/instruments_rig.dart';

/// Sampler's parts, which Simpler's editor does not show: the sample
/// selector, LFO 2 and LFO 3,
/// the oscillator, the shaper, the auxiliary envelope and every modulation
/// connection.
final Set<String> _samplerParts = {
  for (final spec in SamplerSchema(samplerDevices.first).parameters)
    if (spec.name == 'Player/SampleSelector' ||
        spec.name.contains('ModConnections.') ||
        [
          'AuxLfos.',
          'Player/SubOsc/',
          'Shaper/',
          'AuxEnv/',
        ].any(spec.name.startsWith))
      spec.name,
};

/// The devices with an editor, and the settings each keeps as stored and does
/// not show.
final Map<String, Set<String>> _devices = {
  'Drift': {},
  'LoungeLizard': {'PerNotePitchBendRange'},
  // MPE, stored without effect.
  'StringStudio': {
    'PerNotePitchBendRange',
    'ChannelPressureTarget1',
    'ChannelPressureRange1',
    'ChannelPressureTarget2',
    'ChannelPressureRange2',
    'SlideTarget1',
    'SlideRange1',
    'SlideTarget2',
    'SlideRange2',
  },
  'Collision': {
    'PerNotePitchBendRange',
    'MpeCC74Target1/Target',
    'MpeCC74Target1/Amount',
    'MpeCC74Target2/Target',
    'MpeCC74Target2/Amount',
  },
  'UltraAnalog': {
    'PerNotePitchBendRange',
    'MpeCC74Target1',
    'MpeCC74Amount1',
    'MpeCC74Target2',
    'MpeCC74Amount2',
  },
  // Stored without effect.
  'Operator': {'EnvScale/EnvTimeIncludeAttack'},
  'InstrumentVector': {},
  // Played one way by this build.
  for (final device in ['OriginalSimpler', 'MultiSampler'])
    device: {
      'Player/Snap',
      'Player/InterpolationMode',
      'Globals/ModulationResolution',
      'Globals/EnvScale/EnvTimeIncludeAttack',
      // The older filters' type, which sets the filter's level; a preset's
      // own, not a control.
      'Filter/Slot/Value/SimplerFilter/LegacyType',
      // The curve of the zones' crossfades; a preset's own, not a control.
      'Player/MultiSampleMap/LayerCrossfade',
      if (device == 'OriginalSimpler') ..._samplerParts,
    },
  'InstrumentImpulse': {},
  'DrumCell': {},
  'InstrumentMeld': {
    'MeldVoice_EngineA_Oscillator_UseScale',
    'MeldVoice_EngineB_Oscillator_UseScale',
    'MeldVoice_EngineA_Filter_UseScale',
    'MeldVoice_EngineB_Filter_UseScale',
    'MeldVoice_UseScale',
  },
};

/// [tab]'s rows, those of its matrix on every page, and those of every
/// slot.
List<EditorRow> _rowsOf(EditorTab tab) => [
  ...tab.rows,
  if (tab.matrix case final matrix?)
    for (final page in matrix.pages)
      for (final source in matrix.sources) ...matrix.rowsOf(page, source),
  if (tab.slots case final slots?)
    for (var slot = 0; slot < slots.keys.length; slot++) ...slots.rowsOf(slot),
];

void main() {
  test("Sampler's modulation in use shows each connection's target before "
      'its amount', () {
    final matrix = samplerEditorLayout.tabs.last.matrix!;
    final rows = matrix.where('', (p) => p == 'KeyDst/ModConnections.1/Amount');
    expect(rows.single.label, 'key');
    expect(
      [for (final c in rows.single.controls) (c.parameter, c.kind, c.column)],
      [
        ('KeyDst/ModConnections.1/Connection', EditorControlKind.picker, 0),
        ('KeyDst/ModConnections.1/Amount', EditorControlKind.slider, 1),
      ],
    );
    expect(
      rows.single.controls.first.options(AppLocalizationsEn()),
      hasLength(32),
    );
  });

  late InstrumentsRig rig;

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
  });

  tearDown(() => rig.dispose());

  for (final MapEntry(key: device, value: notShown) in _devices.entries) {
    group(device, () {
      test(
        'each control edits its own setting, and none is missed unlisted',
        () {
          final layout = deviceEditorLayoutOf(device)!;
          final placed = [
            for (final tab in layout.tabs) ...[
              for (final row in _rowsOf(tab))
                for (final control in row.shown(all: true)) control.parameter,
              for (final bar in tab.bars) bar.parameter,
            ],
          ];
          expect(placed.toSet(), hasLength(placed.length));
          final settings = {
            for (final p in rig.instruments.parametersOfDevice(device)) p.name,
          };
          expect(placed.toSet().difference(settings), isEmpty);
          expect(settings.difference(placed.toSet()), notShown);
        },
      );

      test('a choice names every value the setting takes', () {
        final layout = deviceEditorLayoutOf(device)!;
        for (final p in rig.instruments.parametersOfDevice(device)) {
          final control = layout.controls[p.name];
          if (control == null) continue;
          final names = control.options(AppLocalizationsEn());
          final choice =
              control.kind == EditorControlKind.picker ||
              control.kind == EditorControlKind.selector;
          expect(
            names,
            hasLength(choice ? p.max.round() - p.min.round() + 1 : 0),
            reason: p.name,
          );
          expect(names.toSet(), hasLength(names.length), reason: p.name);
          if (control.kind == EditorControlKind.check) {
            expect(p.kind, AbletonParameterKind.toggle, reason: p.name);
          }
        }
      });

      test('no two controls of a row share a column', () {
        for (final tab in deviceEditorLayoutOf(device)!.tabs) {
          for (final row in _rowsOf(tab)) {
            final taken = <(int, int?)>{};
            for (final c in row.shown(all: true)) {
              for (var i = 0; i < c.span; i++) {
                expect(c.column + i, lessThan(5), reason: c.parameter);
                for (final mode in c.shownWhen?.values ?? const {null}) {
                  expect(
                    taken.add((c.column + i, mode)),
                    isTrue,
                    reason: c.parameter,
                  );
                }
              }
            }
          }
        }
      });

      for (final l10n in [AppLocalizationsEn(), AppLocalizationsEs()]) {
        test('every name is translated (${l10n.localeName})', () {
          for (final tab in deviceEditorLayoutOf(device)!.tabs) {
            expect(
              l10n.deviceEditorTab(tab.name),
              isNot(l10n.deviceEditorTab('-')),
              reason: tab.name,
            );
            for (final label in [
              ...?tab.matrix?.sources,
              ...?tab.matrix?.pages.where((page) => page.isNotEmpty),
            ]) {
              expect(
                l10n.deviceEditorRow(label),
                isNot(l10n.deviceEditorRow('-')),
                reason: label,
              );
            }
            for (final row in _rowsOf(tab)) {
              expect(
                l10n.deviceEditorRow(row.label),
                isNot(l10n.deviceEditorRow('-')),
                reason: row.label,
              );
              for (final control in row.shown(all: true)) {
                expect(
                  l10n.deviceEditorControl(control.label),
                  isNot(l10n.deviceEditorControl('-')),
                  reason: control.label,
                );
                expect(
                  control.options(l10n),
                  isNot(contains(l10n.deviceEditorOption('-'))),
                  reason: control.parameter,
                );
              }
            }
          }
        });
      }
    });
  }

  test("a row none of whose controls show in the device's mode is left "
      'out', () {
    final sample = deviceEditorLayoutOf('OriginalSimpler')!.tabs.first;
    List<String> rows(double mode) => [
      for (final row in sample.shownRows(
        all: false,
        values: {'Globals/PlaybackMode': mode},
      ))
        row.label,
    ];
    expect(rows(0), isNot(contains('oneShot')));
    expect(rows(1), contains('oneShot'));
  });

  test('a device with no editor has no layout', () {
    expect(deviceEditorLayoutOf('Nope'), isNull);
  });

  test('a 0..1 knob reads what it sets', () {
    String read(String device, String parameter, double value) =>
        deviceEditorLayoutOf(device)!.controls[parameter]!.readout(value);
    const cutoff = 'FilterCutoffFrequency';
    expect(read('StringStudio', cutoff, 0), '30 Hz');
    // Half way is step 64 of 127.
    expect(read('StringStudio', cutoff, 0.5), '834 Hz');
    expect(read('StringStudio', cutoff, 1), '22.00 kHz');
    expect(read('StringStudio', 'FilterEnvelopeAttack', 0), '5 ms');
    expect(read('StringStudio', 'FilterEnvelopeAttack', 1), '15.00 s');
    expect(read('Collision', 'Noise/VelToFreq', -8), '-8.00');
    expect(read('Collision', 'Noise/VelToFreq', 0), '0.00');
    expect(read('Collision', 'Lfo1/Phase', 90), '90°');
    expect(read('Collision', 'Resonator1/StartTime', 0), '1 ms');
    expect(
      read('UltraAnalog', 'SignalChain1/Envelope.0/SustainTime', 0),
      '100 ms',
    );
    expect(
      read('UltraAnalog', 'SignalChain1/Envelope.0/SustainTime', 1),
      '1000 s',
    );
    expect(read('UltraAnalog', 'SignalChain2/LFODelay', 0), '0 ms');
    expect(read('UltraAnalog', 'PitchBendRange', 0.5), '6.0 st');
    const tracking = 'SignalChain1/OscillatorModulation1';
    expect(read('UltraAnalog', tracking, 0), '0%');
    expect(read('UltraAnalog', tracking, 0.5), '100%');
    expect(read('UltraAnalog', tracking, 1), '394%');
    expect(read('StringStudio', 'LFODelay', 0), '0 ms');
    expect(read('StringStudio', 'LFODelay', 1), '5.00 s');
    expect(read('StringStudio', 'LFOFadeIn', 0), '200 ms');
    expect(read('StringStudio', 'VibratoSpeed', 0), '0.25 Hz');
    expect(read('StringStudio', 'VibratoSpeed', 0.5), '5.16 Hz');
    expect(read('StringStudio', 'VibratoSpeed', 1), '10 Hz');
    expect(read('UltraAnalog', 'SignalChain1/LFOSpeed', 1), '17 Hz');
    expect(read('Collision', 'Noise/Freq', 1), '18.00 kHz');
  });

  test('the synced rates are named by their notes', () {
    final l10n = AppLocalizationsEn();
    expect(halvedRateOptions(l10n), hasLength(24));
    expect(halvedRateOptions(l10n).take(3), [
      '16 bars D',
      '16 bars',
      '16 bars T',
    ]);
    expect(halvedRateOptions(l10n).skip(21), ['1/8 D', '1/8', '1/8 T']);
    expect(syncedRateOptions()(l10n).first, '8 bars');
    expect(syncedRateOptions()(l10n).last, '1/64');
  });

  test('settings read in the units a player knows', () {
    expect(editorReadout(EditorUnit.semitonesFrom12, 12), '0 st');
    expect(editorReadout(EditorUnit.semitonesFrom12, 24), '+12 st');
    expect(editorReadout(EditorUnit.semitonesFrom12, 0), '-12 st');
    expect(editorReadout(EditorUnit.octavesInSemitones, 1 / 6), '2.0 st');
    expect(editorReadout(EditorUnit.octavesInSemitones, 1), '12.0 st');
    expect(editorReadout(EditorUnit.centsFromMiddle, 0.5), '0 ct');
    expect(editorReadout(EditorUnit.centsFromMiddle, 1), '+50 ct');
    expect(editorReadout(EditorUnit.percentFromMiddle, 0), '-100%');
    expect(editorReadout(EditorUnit.percentFromMiddle, 0.5), '0%');
    expect(editorReadout(EditorUnit.squaredDetune, 0.5), '0.00 st');
    expect(editorReadout(EditorUnit.squaredDetune, 0.75), '+0.75 st');
    expect(editorReadout(EditorUnit.squaredDetune, 0), '-3.00 st');
    expect(editorReadout(EditorUnit.cents, -12), '-12 ct');
    expect(editorReadout(EditorUnit.milliseconds, 1500), '1.50 s');
    expect(editorReadout(EditorUnit.decibelValue, -50), '-50.0 dB');
    expect(editorReadout(EditorUnit.decibelValue, 0), '0.0 dB');
    expect(editorReadout(EditorUnit.percentPoints, 40), '40%');
    expect(editorReadout(EditorUnit.signedPercentPoints, 40), '+40%');
    expect(editorReadout(EditorUnit.harmonic, 0), '0.5');
    expect(editorReadout(EditorUnit.harmonic, -1), '0.25');
    expect(editorReadout(EditorUnit.harmonic, -2), '0.125');
    expect(editorReadout(EditorUnit.harmonic, 3), '3');
  });
}
