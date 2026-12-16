import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/l10n/l10n.dart';

/// The oscillator waves.
const _waves = ['sine', 'saw', 'rectangle', 'noise'];

/// The filter types of Analog and Tension.
const List<String> analogFilters = [
  'lp12',
  'lp24',
  'bp6',
  'bp12',
  'notch2',
  'notch4',
  'hp12',
  'hp24',
  'formant6',
  'formant12',
];

/// The LFO waves of Analog and Tension.
const List<String> analogLfoWaves = [
  'sine',
  'triangle',
  'rectangle',
  'randomSteps',
  'randomSmooth',
];

/// The cutoff of Analog's and Tension's filter.
const EditorKnob analogCutoff = EditorKnob(30, 22000);

/// An envelope time of Analog and Tension.
const EditorKnob analogEnvelopeTime = EditorKnob(0.005, 15);

/// The LFO speed of Analog and Tension: 3 to 1000 cycles a minute.
const EditorKnob analogLfoSpeed = EditorKnob(3 / 60, 1000 / 60);

/// The voice counts `Polyphony` 0..9 selects in Analog and Tension.
List<String> analogVoiceCounts(AppLocalizations l10n) => [
  l10n.deviceEditorOption('mono'),
  for (final count in const [2, 4, 8, 12, 16, 20, 24, 28, 32]) '$count',
];

/// An LFO of Analog or Tension, its settings named with [prefix].
EditorRow analogLfoRow(String label, String prefix) => EditorRow(label, [
  editorCheck('${prefix}Toggle', 'enabled', 0),
  editorPicker(
    '${prefix}WaveShape',
    'wave',
    1,
    options: namedOptions(analogLfoWaves),
  ),
  editorSelector(
    '${prefix}SyncToggle',
    'rateMode',
    2,
    namedOptions(const ['free', 'sync']),
  ),
  editorSlider(
    '${prefix}Speed',
    'rate',
    3,
    EditorUnit.hertz,
    knob: analogLfoSpeed,
    shownWhen: (name: '${prefix}SyncToggle', values: const {0}),
  ),
  editorPicker(
    '${prefix}Sync',
    'syncedRate',
    3,
    options: halvedRateOptions,
    shownWhen: (name: '${prefix}SyncToggle', values: const {1}),
  ),
]);

/// The unison and glide settings Analog and Tension share.
List<EditorRow> analogVoiceRows() => [
  EditorRow('unison', [
    editorCheck('KeyboardUnisonToggle', 'enabled', 0),
    editorSelector('KeyboardUnison', 'voiceCount', 1, (_) => const ['2', '4']),
    editorSlider('KeyboardDetune', 'detune', 2, EditorUnit.percent),
  ]),
  EditorRow('glide', [
    editorCheck('PortamentoToggle', 'enabled', 0),
    editorSlider('PortamentoTime', 'period', 1, EditorUnit.percent),
  ]),
];

EditorRow _oscillator(int n) {
  final chain = 'SignalChain$n';
  return EditorRow('osc$n', [
    editorPicker(
      '$chain/OscillatorWaveShape',
      'wave',
      0,
      options: namedOptions(_waves),
    ),
    editorStepper('$chain/OscillatorOct', 'octave', 1, EditorUnit.count),
    editorStepper(
      '$chain/OscillatorSemi',
      'semitones',
      2,
      EditorUnit.semitones,
    ),
    editorSlider(
      '$chain/OscillatorDetune',
      'detune',
      3,
      EditorUnit.squaredDetune,
    ),
    editorSlider('$chain/OscillatorLevel', 'level', 4, EditorUnit.percent),
  ]);
}

EditorRow _filter(int n) {
  final chain = 'SignalChain$n';
  return EditorRow('filter$n', [
    editorPicker(
      '$chain/FilterType',
      'type',
      0,
      options: namedOptions(analogFilters),
    ),
    editorSlider(
      '$chain/FilterCutoffFrequency',
      'frequency',
      1,
      EditorUnit.hertz,
      knob: analogCutoff,
    ),
    editorSlider('$chain/FilterQFactor', 'resonance', 2, EditorUnit.percent),
    editorSlider(
      '$chain/FilterEnvCutoffMod',
      'envToFrequency',
      3,
      EditorUnit.signedPercent,
    ),
    editorSlider(
      '$chain/FilterLFOCutoffMod',
      'lfoToFrequency',
      4,
      EditorUnit.signedPercent,
    ),
  ]);
}

EditorRow _envelope(String label, String envelope) => EditorRow(label, [
  for (final (column, (setting, name)) in const [
    ('AttackTime', 'attack'),
    ('DecayTime', 'decay'),
    ('SustainLevel', 'sustain'),
    ('ReleaseTime', 'release'),
  ].indexed)
    editorSlider(
      '$envelope/$setting',
      name,
      column,
      name == 'sustain' ? EditorUnit.percent : EditorUnit.seconds,
      knob: name == 'sustain' ? null : analogEnvelopeTime,
    ),
]);

/// Analog's editor: its main settings.
final DeviceEditorLayout analogEditorLayout = DeviceEditorLayout([
  EditorTab('oscillators', [
    _oscillator(1),
    _oscillator(2),
    EditorRow('noise', [
      editorCheck('NoiseToggle', 'enabled', 0),
      editorSlider(
        'NoiseColor',
        'color',
        1,
        EditorUnit.hertz,
        knob: const EditorKnob(20, 22000),
      ),
      editorSlider('NoiseLevel', 'level', 2, EditorUnit.percent),
    ]),
  ]),
  EditorTab('filters', [_filter(1), _filter(2)]),
  EditorTab('envelopes', [
    _envelope('filterEnv1', 'SignalChain1/Envelope.0'),
    _envelope('ampEnv1', 'SignalChain1/Envelope.1'),
    _envelope('filterEnv2', 'SignalChain2/Envelope.0'),
    _envelope('ampEnv2', 'SignalChain2/Envelope.1'),
  ]),
  EditorTab('lfos', [
    analogLfoRow('lfo1', 'SignalChain1/LFO'),
    analogLfoRow('lfo2', 'SignalChain2/LFO'),
  ]),
  EditorTab('voice', [
    EditorRow('voices', [
      editorSlider('Volume', 'volume', 0, EditorUnit.percent),
      editorPicker('Polyphony', 'voiceCount', 1, options: analogVoiceCounts),
    ]),
    ...analogVoiceRows(),
    EditorRow('pitch', [
      editorStepper('Octave', 'octave', 0, EditorUnit.count),
      editorStepper('Transpose', 'transpose', 1, EditorUnit.semitones),
      editorSlider('KeyboardFineTune', 'detune', 2, EditorUnit.centsFromMiddle),
    ]),
  ]),
]);
