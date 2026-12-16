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

/// What the LFO, the pitch envelope and the MIDI routes modulate, in the
/// order of `LE_OPERATOR_DESTS`.
const _targets = [
  'off',
  'levelA',
  'levelB',
  'levelC',
  'levelD',
  'crossfadeAC',
  'crossfadeBD',
  'feedback',
  'fixedFrequency',
  'fmDrive',
  'filterFrequency',
  'filterQ',
  'filterResonance',
  'filterMorph',
  'filterDrive',
  'filterEnvelope',
  'shaperDrive',
  'lfoRate',
  'lfoAmount',
  'pitchEnvelope',
  'volume',
  'pan',
  'tone',
  'times',
];

/// The wave an oscillator plays when it plays the drawn one.
const operatorDrawnWave = 22;

/// The setting that picks the wave of oscillator [i] (0..3: A..D).
String operatorWaveForm(int i) => 'Operator.$i/WaveForm';

/// The setting of harmonic [k] (0..63) of oscillator [i]'s drawn wave.
String operatorHarmonic(int i, int k) =>
    'Operator.$i/UserHarmonics/Harmonics.$k';

/// The setting of how many harmonics oscillator [i]'s drawn wave has: 16 << it.
String operatorHarmonicCount(int i) => 'Operator.$i/UserHarmonics/NumHarmonics';

/// What More settings adds for oscillator [i].
List<EditorRow> _oscillatorMore(int i) {
  final op = 'Operator.$i';
  return [
    EditorRow(
      'osc${_operators[i]}Pitch',
      const [],
      more: [
        editorCheck('$op/Tune/FixedFrequencyOn', 'fixedFrequency', 0),
        editorSlider(
          '$op/Tune/VelCoarseScale',
          'coarseByVelocity',
          1,
          EditorUnit.signedPercentPoints,
        ),
        editorCheck('$op/Tune/VelCoarseScaleQuantized', 'wholeSteps', 2),
        editorCheck('$op/LfoOn', 'lfoOn', 3),
        editorCheck('$op/PitchEnvOn', 'pitchEnvOn', 4),
      ],
    ),
    EditorRow(
      'osc${_operators[i]}Notes',
      const [],
      more: [
        editorCheck('$op/Retrigger', 'resetPhase', 0),
        editorSlider('$op/Phase', 'startPhase', 1, EditorUnit.percentPoints),
        editorSlider(
          '$op/VelScale',
          'levelByVelocity',
          2,
          EditorUnit.signedPercentPoints,
        ),
        editorSlider(
          '$op/KeyScale',
          'levelByKey',
          3,
          EditorUnit.signedPercentPoints,
        ),
        editorSlider('$op/Feedback', 'feedback', 4, EditorUnit.percentPoints),
      ],
    ),
  ];
}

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

/// How much the velocity shortens or lengthens [envelope]'s times.
EditorControl _timesByVelocity(String envelope) => editorSlider(
  '$envelope/TimeVelScale',
  'timesByVelocity',
  4,
  EditorUnit.signedPercentPoints,
);

/// What More settings adds under [envelope]'s times, its rows named from
/// [label]: the levels it runs between in [level], its curves and its loop.
List<EditorRow> _envelopeMore(
  String label,
  String envelope,
  EditorUnit level,
) => [
  EditorRow(
    '${label}Shape',
    const [],
    more: [
      editorSlider('$envelope/AttackLevel', 'startLevel', 0, level),
      editorSlider(
        '$envelope/AttackSlope',
        'attackCurve',
        1,
        EditorUnit.signedPercent,
      ),
      editorSlider('$envelope/DecayLevel', 'peakLevel', 2, level),
      editorSlider(
        '$envelope/DecaySlope',
        'decayCurve',
        3,
        EditorUnit.signedPercent,
      ),
      editorSlider('$envelope/ReleaseLevel', 'endLevel', 4, level),
    ],
  ),
  EditorRow(
    '${label}Loop',
    const [],
    more: [
      editorPicker(
        '$envelope/LoopMode',
        'loop',
        0,
        options: namedOptions(const ['off', 'loop', 'beat', 'sync', 'trigger']),
      ),
      editorSlider(
        '$envelope/LoopTime',
        'loopTime',
        1,
        EditorUnit.milliseconds,
        scale: EditorScale.log,
        shownWhen: (name: '$envelope/LoopMode', values: const {1}),
      ),
      editorPicker(
        '$envelope/RepeatTime',
        'repeatTime',
        1,
        options: syncedRateOptions(_syncedRates),
        shownWhen: (name: '$envelope/LoopMode', values: const {2, 3}),
      ),
      editorSlider(
        '$envelope/ReleaseSlope',
        'releaseCurve',
        2,
        EditorUnit.signedPercent,
      ),
    ],
  ),
];

/// The two targets of the MIDI source stored as [source].
EditorRow _route(
  String label,
  String source, {
  List<EditorControl> more = const [],
}) => EditorRow(
  label,
  const [],
  more: [
    for (var i = 0; i < 2; i++) ...[
      editorPicker(
        'MidiCtrl/$source/ModConnections.$i/Connection',
        'target${i + 1}',
        i * 2,
        options: namedOptions(_targets),
      ),
      editorSlider(
        'MidiCtrl/$source/ModConnections.$i/Amount',
        'amount${i + 1}',
        i * 2 + 1,
        EditorUnit.signedPercentPoints,
      ),
    ],
    ...more,
  ],
);

/// The drawn wave of oscillator [i], under its bars.
EditorRow _drawnWave(int i) {
  final wave = 'Operator.$i/UserHarmonics';
  return EditorRow('osc${_operators[i]}', [
    editorSelector(
      operatorHarmonicCount(i),
      'harmonicCount',
      1,
      (_) => const ['16', '32', '64'],
    ),
    editorPicker(
      '$wave/ExpansionMode',
      'repeatAbove',
      2,
      options: namedOptions(const [
        'off',
        'veryBright',
        'bright',
        'medium',
        'soft',
        'verySoft',
      ]),
    ),
    editorCheck('$wave/Normalize', 'evenLoudness', 3),
  ]);
}

/// Operator's editor. The setting that says whether the envelopes' times
/// scale the attack is stored without effect, and not shown.
final DeviceEditorLayout operatorEditorLayout = DeviceEditorLayout([
  EditorTab('oscillators', [
    for (var i = 0; i < _operators.length; i++) ...[
      _oscillator(i),
      ..._oscillatorMore(i),
    ],
  ]),
  EditorTab('envelopes', [
    for (final (i, name) in _operators.indexed) ...[
      EditorRow(
        'env$name',
        _adsr('Operator.$i/Envelope', EditorUnit.decibels),
        more: [_timesByVelocity('Operator.$i/Envelope')],
      ),
      ..._envelopeMore('env$name', 'Operator.$i/Envelope', EditorUnit.decibels),
    ],
    EditorRow(
      'envTimes',
      const [],
      more: [
        editorSlider(
          'EnvScale/EnvTime',
          'times',
          0,
          EditorUnit.signedPercentPoints,
        ),
        editorSlider(
          'EnvScale/EnvTimeKeyScale',
          'timesByKey',
          1,
          EditorUnit.signedPercentPoints,
        ),
      ],
    ),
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
    EditorRow(
      'filterCharacter',
      const [],
      more: [
        editorSelector(
          'Filter/Slope',
          'slope',
          0,
          (_) => const ['12 dB', '24 dB'],
        ),
        editorPicker(
          'Filter/CircuitLpHp',
          'circuit',
          1,
          options: namedOptions(const ['clean', 'osr', 'ms2', 'smp', 'prd']),
          shownWhen: (name: 'Filter/Type', values: const {0, 1}),
        ),
        editorPicker(
          'Filter/CircuitBpNoMo',
          'circuit',
          1,
          options: namedOptions(const ['clean', 'osr']),
          shownWhen: (name: 'Filter/Type', values: const {2, 3, 4}),
        ),
        editorSlider('Filter/Drive', 'drive', 2, EditorUnit.decibelValue),
        editorSlider(
          'Filter/Morph',
          'morph',
          3,
          EditorUnit.percent,
          shownWhen: (name: 'Filter/Type', values: const {4}),
        ),
      ],
    ),
    EditorRow(
      'filterNotes',
      const [],
      more: [
        editorSlider(
          'Filter/FrequencyVelScale',
          'frequencyByVelocity',
          0,
          EditorUnit.signedPercentPoints,
        ),
        editorSlider(
          'Filter/FrequencyKeyScale',
          'frequencyByKey',
          1,
          EditorUnit.signedPercentPoints,
        ),
        editorCheck('Filter/LfoOn', 'lfoOn', 2),
      ],
    ),
    EditorRow(
      'envelope',
      _adsr('Filter/Envelope', EditorUnit.percent),
      more: [_timesByVelocity('Filter/Envelope')],
    ),
    ..._envelopeMore('envelope', 'Filter/Envelope', EditorUnit.percent),
    EditorRow(
      'shaper',
      const [],
      more: [
        editorPicker(
          'Shaper/Type',
          'type',
          0,
          options: namedOptions(const [
            'off',
            'soft',
            'hard',
            'sine',
            'fourBit',
          ]),
        ),
        editorSlider('Shaper/Drive', 'drive', 1, EditorUnit.decibelValue),
        editorSlider('Shaper/DryWet', 'mix', 2, EditorUnit.percentPoints),
      ],
    ),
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
    EditorRow(
      'rate',
      more: [
        editorSlider('Lfo/LfoRateKeyScale', 'rateByKey', 3, EditorUnit.percent),
        editorCheck('Lfo/LfoPitchEnvOn', 'rateByPitchEnv', 4),
      ],
      [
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
      ],
    ),
    EditorRow(
      'lfoTargets',
      const [],
      more: [
        editorSlider(
          'Lfo/LfoAmountA',
          'toPitchFilter',
          0,
          EditorUnit.percentPoints,
        ),
        editorPicker(
          'Lfo/ModDst/Connection',
          'target',
          1,
          options: namedOptions(_targets),
        ),
        editorSlider(
          'Lfo/ModDst/Amount',
          'targetAmount',
          2,
          EditorUnit.signedPercentPoints,
        ),
        editorSlider(
          'Lfo/LfoAmountVelScale',
          'amountByVelocity',
          3,
          EditorUnit.signedPercent,
        ),
      ],
    ),
    EditorRow(
      'lfoEnv',
      const [],
      more: [
        ..._adsr('Lfo/LfoEnv', EditorUnit.percent),
        _timesByVelocity('Lfo/LfoEnv'),
      ],
    ),
    ..._envelopeMore('lfoEnv', 'Lfo/LfoEnv', EditorUnit.percent),
    EditorRow(
      'pitchEnv',
      [
        editorCheck('PitchEnv/PitchEnvOn', 'enabled', 0),
        editorSlider(
          'PitchEnv/PitchEnv/EnvelopeAmount',
          'amount',
          1,
          EditorUnit.signedPercent,
        ),
      ],
      more: [
        editorSlider(
          'PitchEnv/PitchEnvAmountA',
          'toPitch',
          2,
          EditorUnit.percentPoints,
        ),
        editorPicker(
          'PitchEnv/ModDst/Connection',
          'target',
          3,
          options: namedOptions(_targets),
        ),
        editorSlider(
          'PitchEnv/ModDst/Amount',
          'targetAmount',
          4,
          EditorUnit.signedPercentPoints,
        ),
      ],
    ),
    EditorRow(
      'pitchEnvTimes',
      const [],
      more: [
        ..._adsr('PitchEnv/PitchEnv', EditorUnit.fineSemitones),
        _timesByVelocity('PitchEnv/PitchEnv'),
      ],
    ),
    ..._envelopeMore('pitchEnv', 'PitchEnv/PitchEnv', EditorUnit.fineSemitones),
  ]),
  EditorTab('voice', [
    EditorRow(
      'routing',
      [
        EditorControl(
          'Globals/Algorithm',
          'algorithm',
          kind: EditorControlKind.picker,
          column: 0,
          span: 2,
          options: (_) => _algorithms,
        ),
        editorSlider('Globals/Tone', 'tone', 2, EditorUnit.percent),
      ],
      more: [
        editorCheck('Globals/Interpolation', 'interpolation', 3),
        editorCheck('Globals/AntiAlias', 'antiAlias', 4),
      ],
    ),
    EditorRow(
      'voices',
      more: [editorCheck('Globals/RetriggerMode', 'reuseVoice', 4)],
      [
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
      ],
    ),
    EditorRow(
      'panorama',
      const [],
      more: [
        editorSlider(
          'Globals/PanoramaKeyScale',
          'panByKey',
          0,
          EditorUnit.percentPoints,
        ),
        editorSlider(
          'Globals/PanoramaRndScale',
          'randomPan',
          1,
          EditorUnit.percentPoints,
        ),
      ],
    ),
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
    _route('velocity', 'VelDst'),
    _route(
      'key',
      'KeyDst',
      more: [
        editorStepper(
          'MidiCtrl/NeutralKey',
          'middleKey',
          4,
          EditorUnit.noteName,
        ),
      ],
    ),
    _route('pressure', 'MidiCtrl.0'),
    _route('pitchBend', 'MidiCtrl.1'),
    _route('modWheel', 'MidiCtrl.2'),
  ]),
  EditorTab(
    'drawnWave',
    [for (var i = 0; i < _operators.length; i++) _drawnWave(i)],
    panel: EditorTabPanel.drawnWave,
    bars: [
      for (var i = 0; i < _operators.length; i++)
        for (var k = 0; k < 64; k++)
          editorSlider(
            operatorHarmonic(i, k),
            'harmonicLevel',
            0,
            EditorUnit.percent,
          ),
    ],
  ),
]);
