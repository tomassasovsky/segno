import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/l10n/l10n.dart';

/// The waves, in the order `tables_build` in `operator_voice.c` builds them;
/// the number is how many harmonics a saw or square has.
List<String> _waves(AppLocalizations l10n) {
  final saw = l10n.deviceEditorOption('saw');
  final square = l10n.deviceEditorOption('square');
  const harmonics = [3, 4, 6, 8, 16, 32, 64];
  return [
    ...namedOptions(const ['sine', 'sine4', 'sine8'])(l10n),
    for (final count in harmonics) '$saw $count',
    l10n.deviceEditorOption('sawDigital'),
    for (final count in harmonics) '$square $count',
    ...namedOptions(const [
      'squareDigital',
      'triangle',
      'noiseLooped',
      'noiseWhite',
      'user',
    ])(l10n),
  ];
}

/// What each algorithm plays, from `kIn` and `kOut` in `operator_voice.c`:
/// an operator before `>` modulates the one after it; the last of each
/// chain is heard.
const _algorithms = [
  'D > C > B > A',
  '(C + D) > B > A',
  'C > B > A, D > A',
  'D > (B + C) > A',
  'D > C > (A + B)',
  'D > C > B, A',
  '(B + C + D) > A',
  'B > A, D > C',
  'D > (A + B + C)',
  'D > C, A, B',
  'A, B, C, D',
];

/// The synced rates `LE_OPERATOR_LFO_SYNCED_RATE` 0..14, in bars.
const List<(int, int)> _syncedRates = [
  (1, 48),
  (1, 32),
  (1, 24),
  (1, 16),
  (1, 12),
  (1, 8),
  (1, 6),
  (1, 4),
  (1, 3),
  (1, 2),
  (1, 1),
  (3, 2),
  (2, 1),
  (3, 1),
  (4, 1),
];

const _operators = ['A', 'B', 'C', 'D'];

EditorRow _oscillator(int i) {
  final op = 'Operator.$i';
  final fixed = '$op/Tune/FixedFrequencyOn';
  return EditorRow('osc${_operators[i]}', [
    editorCheck('$op/IsOn', 'enabled', 0),
    editorPicker('$op/WaveForm', 'wave', 1, options: _waves),
    editorStepper(
      '$op/Tune/Coarse',
      'coarse',
      2,
      EditorUnit.harmonic,
      shownWhen: (name: fixed, values: const {0}),
    ),
    editorSlider(
      '$op/Tune/Fine',
      'fine',
      3,
      EditorUnit.count,
      shownWhen: (name: fixed, values: const {0}),
    ),
    editorSlider(
      '$op/Tune/FixedFrequency',
      'frequency',
      2,
      EditorUnit.hertz,
      scale: EditorScale.log,
      shownWhen: (name: fixed, values: const {1}),
    ),
    editorPicker(
      '$op/Tune/FixedFrequencyMulti',
      'multiplier',
      3,
      options: (_) => const ['×0', '×0.001', '×0.01', '×0.1', '×1', '×10'],
      shownWhen: (name: fixed, values: const {1}),
    ),
    editorSlider('$op/Volume', 'level', 4, EditorUnit.decibels),
  ]);
}

List<EditorControl> _adsr(String envelope, EditorUnit level) => [
  for (final (column, (setting, name)) in const [
    ('AttackTime', 'attack'),
    ('DecayTime', 'decay'),
    ('SustainLevel', 'sustain'),
    ('ReleaseTime', 'release'),
  ].indexed)
    if (name == 'sustain')
      editorSlider('$envelope/$setting', name, column, level)
    else
      editorSlider(
        '$envelope/$setting',
        name,
        column,
        EditorUnit.milliseconds,
        scale: EditorScale.log,
      ),
];

/// Operator's editor: its main settings.
final DeviceEditorLayout operatorEditorLayout = DeviceEditorLayout([
  EditorTab('oscillators', [
    for (var i = 0; i < _operators.length; i++) _oscillator(i),
  ]),
  EditorTab('envelopes', [
    for (final (i, name) in _operators.indexed)
      EditorRow('env$name', _adsr('Operator.$i/Envelope', EditorUnit.decibels)),
  ]),
  EditorTab('filter', [
    EditorRow('filter', [
      editorCheck('Filter/OnOff', 'enabled', 0),
      editorPicker(
        'Filter/Type',
        'type',
        1,
        options: namedOptions(const [
          'lowPass',
          'highPass',
          'bandPass',
          'notch',
          'morph',
        ]),
      ),
      editorSlider(
        'Filter/Frequency',
        'frequency',
        2,
        EditorUnit.hertz,
        scale: EditorScale.log,
      ),
      editorSlider('Filter/Resonance', 'resonance', 3, EditorUnit.percent),
      editorSlider(
        'Filter/EnvelopeAmount',
        'envToFrequency',
        4,
        EditorUnit.signedPercentPoints,
      ),
    ]),
    EditorRow('envelope', _adsr('Filter/Envelope', EditorUnit.percent)),
  ]),
  EditorTab('lfo', [
    EditorRow('lfo', [
      editorCheck('Lfo/LfoOn', 'enabled', 0),
      editorPicker(
        'Lfo/LfoType',
        'shape',
        1,
        options: namedOptions(const [
          'sine',
          'square',
          'triangle',
          'sawUp',
          'sawDown',
          'randomSteps',
          'noise',
        ]),
      ),
      editorSlider('Lfo/LfoAmount', 'amount', 2, EditorUnit.percent),
      editorCheck('Lfo/LfoRetrigger', 'retrigger', 3),
    ]),
    EditorRow('rate', [
      editorSelector(
        'Lfo/LfoRange',
        'rateMode',
        0,
        namedOptions(const ['low', 'high', 'sync']),
        span: 2,
      ),
      editorSlider(
        'Lfo/LfoRate',
        'rate',
        2,
        EditorUnit.count,
        shownWhen: (name: 'Lfo/LfoRange', values: const {0, 1}),
      ),
      editorPicker(
        'Lfo/LfoRateSynced',
        'syncedRate',
        2,
        options: syncedRateOptions(_syncedRates),
        shownWhen: (name: 'Lfo/LfoRange', values: const {2}),
      ),
    ]),
    EditorRow('pitchEnv', [
      editorCheck('PitchEnv/PitchEnvOn', 'enabled', 0),
      editorSlider(
        'PitchEnv/PitchEnv/EnvelopeAmount',
        'amount',
        1,
        EditorUnit.signedPercent,
      ),
    ]),
  ]),
  EditorTab('voice', [
    EditorRow('routing', [
      EditorControl(
        'Globals/Algorithm',
        'algorithm',
        kind: EditorControlKind.picker,
        column: 0,
        span: 2,
        options: (_) => _algorithms,
      ),
      editorSlider('Globals/Tone', 'tone', 2, EditorUnit.percent),
    ]),
    EditorRow('voices', [
      editorPicker(
        'Globals/NumVoices',
        'voiceCount',
        0,
        options: (_) => [
          for (final count in const [
            1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 16, 20, 24, 32, 48, //
          ])
            '$count',
        ],
      ),
      editorSlider(
        'Globals/SpreadAmount',
        'spread',
        1,
        EditorUnit.percentPoints,
      ),
      editorSlider('Globals/Panorama', 'pan', 2, EditorUnit.signedPercent),
      editorSlider('Globals/Volume', 'volume', 3, EditorUnit.decibels),
    ]),
    EditorRow('pitch', [
      editorStepper('Globals/Transpose', 'transpose', 0, EditorUnit.semitones),
      editorStepper(
        'Globals/PitchBendRange',
        'pitchBendRange',
        1,
        EditorUnit.semitones,
      ),
    ]),
    EditorRow('glide', [
      editorCheck('Globals/PortamentoOn', 'enabled', 0),
      editorSlider(
        'Globals/PortamentoTime',
        'period',
        1,
        EditorUnit.milliseconds,
        scale: EditorScale.log,
      ),
    ]),
  ]),
]);
