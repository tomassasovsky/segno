import 'package:segno/instruments/view/device_editor_layout.dart';

const _oscillators = ['1', '2'];
const _filters = ['1', '2'];

/// An envelope time: fine near zero, up to 20 s.
EditorControl _time(String parameter, String label, int column) => editorSlider(
  parameter,
  label,
  column,
  EditorUnit.seconds,
  scale: EditorScale.power,
  curve: 5,
);

List<EditorRow> _oscillator(String n) {
  final osc = 'Voice_Oscillator$n';
  return [
    EditorRow('osc$n', [
      editorCheck('${osc}_On', 'enabled', 0),
      editorSlider(
        '${osc}_Wavetables_WavePosition',
        'position',
        1,
        EditorUnit.percent,
      ),
      editorStepper(
        '${osc}_Pitch_Transpose',
        'transpose',
        2,
        EditorUnit.semitones,
      ),
      editorSlider('${osc}_Gain', 'level', 3, EditorUnit.decibels),
      editorSlider('${osc}_Pan', 'pan', 4, EditorUnit.signedPercent),
    ]),
    EditorRow('osc${n}Fx', [
      editorPicker(
        '${osc}_Effects_EffectMode',
        'effect',
        0,
        options: namedOptions(const ['none', 'fm', 'classic', 'modern']),
      ),
      editorSlider(
        '${osc}_Effects_Effect1',
        'effect1',
        1,
        EditorUnit.signedPercent,
        shownWhen: (name: '${osc}_Effects_EffectMode', values: const {1, 2, 3}),
      ),
      editorSlider(
        '${osc}_Effects_Effect2',
        'effect2',
        2,
        EditorUnit.percent,
        shownWhen: (name: '${osc}_Effects_EffectMode', values: const {1, 2, 3}),
      ),
    ]),
    EditorRow(
      'osc${n}Pitch',
      const [],
      more: [
        editorSlider(
          '${osc}_Pitch_Detune',
          'detune',
          0,
          EditorUnit.fineSemitones,
        ),
      ],
    ),
  ];
}

final _sub = EditorRow('sub', [
  editorCheck('Voice_SubOscillator_On', 'enabled', 0),
  editorSlider('Voice_SubOscillator_Tone', 'tone', 1, EditorUnit.percent),
  editorStepper(
    'Voice_SubOscillator_Transpose',
    'octaveDown',
    2,
    EditorUnit.count,
  ),
  editorSlider('Voice_SubOscillator_Gain', 'level', 3, EditorUnit.decibels),
]);

List<EditorRow> _filter(String n) {
  final filter = 'Voice_Filter$n';
  final type = '${filter}_Type';
  return [
    EditorRow('filter$n', [
      editorCheck('${filter}_On', 'enabled', 0),
      editorPicker(
        type,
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
        '${filter}_Frequency',
        'frequency',
        2,
        EditorUnit.hertz,
        scale: EditorScale.log,
      ),
      editorSlider('${filter}_Resonance', 'resonance', 3, EditorUnit.percent),
      editorSlider(
        '${filter}_Morph',
        'morph',
        4,
        EditorUnit.percent,
        shownWhen: (name: type, values: const {4}),
      ),
    ]),
    EditorRow(
      'filter${n}Circuit',
      const [],
      more: [
        editorPicker(
          '${filter}_CircuitLpHp',
          'circuit',
          0,
          options: namedOptions(const ['clean', 'osr', 'ms2', 'smp', 'prd']),
          shownWhen: (name: type, values: const {0, 1}),
        ),
        editorPicker(
          '${filter}_CircuitBpNoMo',
          'circuit',
          0,
          options: namedOptions(const ['clean', 'osr']),
          shownWhen: (name: type, values: const {2, 3, 4}),
        ),
        editorSelector(
          '${filter}_Slope',
          'slope',
          1,
          (_) => const ['12 dB', '24 dB'],
        ),
        editorSlider('${filter}_Drive', 'drive', 2, EditorUnit.decibelValue),
      ],
    ),
  ];
}

/// The loop modes of the envelopes.
final EditorOptions _loops = namedOptions(const ['none', 'trigger', 'loop']);

/// The curves of [env]'s three times.
EditorRow _curves(String label, String env) => EditorRow(
  label,
  const [],
  more: [
    for (final (column, (setting, name)) in const [
      ('Attack', 'attackCurve'),
      ('Decay', 'decayCurve'),
      ('Release', 'releaseCurve'),
    ].indexed)
      editorSlider(
        '${env}_Slopes_$setting',
        name,
        column,
        EditorUnit.signedPercent,
      ),
  ],
);

const _amp = 'Voice_Modulators_AmpEnvelope';

final List<EditorRow> _ampEnvelope = [
  EditorRow(
    'ampEnv',
    [
      _time('${_amp}_Times_Attack', 'attack', 0),
      _time('${_amp}_Times_Decay', 'decay', 1),
      editorSlider('${_amp}_Sustain', 'sustain', 2, EditorUnit.percent),
      _time('${_amp}_Times_Release', 'release', 3),
    ],
    more: [editorPicker('${_amp}_LoopMode', 'loop', 4, options: _loops)],
  ),
  _curves('ampEnvCurves', _amp),
];

List<EditorRow> _envelope(String n) {
  final env = 'Voice_Modulators_Envelope$n';
  return [
    EditorRow(
      'env$n',
      [
        _time('${env}_Times_Attack', 'attack', 0),
        _time('${env}_Times_Decay', 'decay', 1),
        editorSlider('${env}_Values_Sustain', 'sustain', 2, EditorUnit.percent),
        _time('${env}_Times_Release', 'release', 3),
      ],
      more: [editorPicker('${env}_LoopMode', 'loop', 4, options: _loops)],
    ),
    EditorRow(
      'env${n}Levels',
      const [],
      more: [
        for (final (column, (setting, name)) in const [
          ('Initial', 'startLevel'),
          ('Peak', 'peakLevel'),
          ('Final', 'endLevel'),
        ].indexed)
          editorSlider(
            '${env}_Values_$setting',
            name,
            column,
            EditorUnit.percent,
          ),
      ],
    ),
    _curves('env${n}Curves', env),
  ];
}

List<EditorRow> _lfo(String n) {
  final lfo = 'Voice_Modulators_Lfo$n';
  final sync = '${lfo}_Time_Sync';
  return [
    EditorRow('lfo$n', [
      editorPicker(
        '${lfo}_Shape_Type',
        'wave',
        0,
        options: namedOptions(const [
          'sine',
          'triangle',
          'saw',
          'square',
          'random',
        ]),
      ),
      editorSelector(sync, 'rateMode', 1, namedOptions(const ['free', 'sync'])),
      editorSlider(
        '${lfo}_Time_Rate',
        'rate',
        2,
        EditorUnit.hertz,
        scale: EditorScale.log,
        shownWhen: (name: sync, values: const {0}),
      ),
      editorPicker(
        '${lfo}_Time_SyncedRate',
        'syncedRate',
        2,
        options: syncedRateOptions(),
        shownWhen: (name: sync, values: const {1}),
      ),
      editorSlider('${lfo}_Shape_Amount', 'amount', 3, EditorUnit.percent),
      editorSlider(
        '${lfo}_Shape_Shaping',
        'shaping',
        4,
        EditorUnit.signedPercent,
      ),
    ]),
    EditorRow(
      'lfo${n}Start',
      const [],
      more: [
        editorCheck('${lfo}_Retrigger', 'retrigger', 0),
        editorSlider(
          '${lfo}_Shape_PhaseOffset',
          'startPhase',
          1,
          EditorUnit.degrees,
        ),
        _time('${lfo}_Time_AttackTime', 'fadeIn', 2),
      ],
    ),
  ];
}

/// What gives an amount in Wavetable's matrix, in the order its presets
/// store them (`ModulationAmounts.0` to `.12`), by its [EditorRow.label].
const List<String> wavetableModulationSources = [
  'ampEnv',
  'env2',
  'env3',
  'lfo1',
  'lfo2',
  'velocity',
  'note',
  'pitchBend',
  'pressure',
  'modWheel',
  'random',
  'noteBend',
  'slide',
];

String _env(String env, String setting) => 'Voice_Modulators_${env}_$setting';

/// The targets of one source, as the modulation tab shows them, each
/// named for its part, so the amounts in use read apart.
final List<(String, List<(String, String)>)> _modulationRows = [
  for (final n in _oscillators)
    (
      'osc$n',
      [
        ('Voice_Oscillator${n}_Pitch_PitchModulation', 'osc${n}Pitch'),
        ('Voice_Oscillator${n}_Wavetables_WavePosition', 'osc${n}Position'),
        ('Voice_Oscillator${n}_Effects_Effect1', 'osc${n}Effect1'),
        ('Voice_Oscillator${n}_Effects_Effect2', 'osc${n}Effect2'),
        ('Voice_Oscillator${n}_Gain', 'osc${n}Level'),
      ],
    ),
  (
    'mixer',
    [
      ('Voice_Oscillator1_Pan', 'osc1Pan'),
      ('Voice_Oscillator2_Pan', 'osc2Pan'),
      ('Voice_SubOscillator_Tone', 'subTone'),
      ('Voice_SubOscillator_Gain', 'subLevel'),
      ('Voice_Unison_Amount', 'unisonAmount'),
    ],
  ),
  for (final n in _filters)
    (
      'filter$n',
      [
        ('Voice_Filter${n}_Frequency', 'filter${n}Frequency'),
        ('Voice_Filter${n}_Resonance', 'filter${n}Resonance'),
        ('Voice_Filter${n}_Drive', 'filter${n}Drive'),
        ('Voice_Filter${n}_Morph', 'filter${n}Morph'),
      ],
    ),
  (
    'ampEnv',
    [
      (_env('AmpEnvelope', 'Times_Attack'), 'ampAttack'),
      (_env('AmpEnvelope', 'Times_Decay'), 'ampDecay'),
      (_env('AmpEnvelope', 'Sustain'), 'ampSustain'),
      (_env('AmpEnvelope', 'Times_Release'), 'ampRelease'),
    ],
  ),
  for (final n in const ['2', '3']) ...[
    (
      'env$n',
      [
        (_env('Envelope$n', 'Times_Attack'), 'env${n}Attack'),
        (_env('Envelope$n', 'Times_Decay'), 'env${n}Decay'),
        (_env('Envelope$n', 'Values_Sustain'), 'env${n}Sustain'),
        (_env('Envelope$n', 'Times_Release'), 'env${n}Release'),
      ],
    ),
    (
      'env${n}Levels',
      [
        (_env('Envelope$n', 'Values_Initial'), 'env${n}Start'),
        (_env('Envelope$n', 'Values_Peak'), 'env${n}Peak'),
        (_env('Envelope$n', 'Values_Final'), 'env${n}End'),
      ],
    ),
  ],
  for (final n in const ['1', '2'])
    (
      'lfo$n',
      [
        (_env('Lfo$n', 'Shape_Amount'), 'lfo${n}Amount'),
        (_env('Lfo$n', 'Shape_Shaping'), 'lfo${n}Shaping'),
        (_env('Lfo$n', 'Time_UnifiedRateModulation'), 'lfo${n}Rate'),
      ],
    ),
  (
    'global',
    [
      ('Voice_Modulators_TimeScale', 'envelopeTimes'),
      ('Voice_Modulators_Amount', 'modAmount'),
      ('Voice_Global_AmpModulation', 'volume'),
      ('Voice_Global_PitchModulation', 'pitch'),
      ('Voice_Global_Glide', 'glide'),
    ],
  ),
];

/// What [source] (one of [wavetableModulationSources]) changes.
List<EditorRow> wavetableModulationRows(String source) {
  final at = wavetableModulationSources.indexOf(source);
  return [
    for (final (label, targets) in _modulationRows)
      EditorRow(label, [
        for (final (column, (target, name)) in targets.indexed)
          editorSlider(
            'ModulationConnections/$target/ModulationAmounts.$at',
            name,
            column,
            EditorUnit.signedPercent,
            fromMiddle: true,
          ),
      ]),
  ];
}

/// Wavetable's editor. The wavetables the oscillators play come with the
/// preset and are not chosen here.
final DeviceEditorLayout wavetableEditorLayout = DeviceEditorLayout([
  EditorTab('oscillators', [
    for (final n in _oscillators) ..._oscillator(n),
    _sub,
  ]),
  EditorTab('filters', [
    for (final n in _filters) ..._filter(n),
    EditorRow('routing', [
      editorSelector(
        'Voice_Global_FilterRouting',
        'routing',
        0,
        namedOptions(const ['serial', 'parallel', 'split']),
        span: 2,
      ),
    ]),
  ]),
  EditorTab('envelopes', [
    ..._ampEnvelope,
    for (final n in const ['2', '3']) ..._envelope(n),
    EditorRow('envTimes', [
      editorSlider(
        'Voice_Modulators_TimeScale',
        'times',
        0,
        EditorUnit.signedPercent,
      ),
    ]),
  ]),
  EditorTab('lfos', [
    for (final n in const ['1', '2']) ..._lfo(n),
  ]),
  EditorTab('voice', [
    EditorRow('voices', [
      editorSelector(
        'MonoPoly',
        'voiceMode',
        0,
        namedOptions(const ['mono', 'poly']),
      ),
      editorPicker(
        'PolyVoices',
        'voiceCount',
        1,
        options: (_) => const ['2', '3', '4', '5', '6', '7', '8'],
      ),
      _time('Voice_Global_Glide', 'glide', 2),
      editorStepper(
        'Voice_Global_Transpose',
        'transpose',
        3,
        EditorUnit.semitones,
      ),
      editorSlider('Volume', 'volume', 4, EditorUnit.decibels),
    ]),
    EditorRow('unison', [
      editorPicker(
        'Voice_Unison_Mode',
        'mode',
        0,
        options: namedOptions(const [
          'none',
          'classic',
          'shimmer',
          'noise',
          'phaseSync',
          'positionSpread',
          'randomNote',
        ]),
      ),
      editorStepper(
        'Voice_Unison_VoiceCount',
        'unisonVoices',
        1,
        EditorUnit.count,
        shownWhen: (
          name: 'Voice_Unison_Mode',
          values: const {1, 2, 3, 4, 5, 6},
        ),
      ),
      editorSlider(
        'Voice_Unison_Amount',
        'amount',
        2,
        EditorUnit.percent,
        shownWhen: (
          name: 'Voice_Unison_Mode',
          values: const {1, 2, 3, 4, 5, 6},
        ),
      ),
    ]),
    EditorRow('output', [
      editorSlider(
        'Voice_Modulators_Amount',
        'modAmount',
        0,
        EditorUnit.percent,
      ),
      editorCheck('HiQ', 'highQuality', 1),
    ]),
  ]),
  EditorTab.modulation(
    EditorMatrix(
      sources: wavetableModulationSources,
      // They move only for MPE controllers, which Segno does not read.
      unoffered: const {'noteBend', 'slide'},
      rowsOf: (_, source) => wavetableModulationRows(source),
    ),
  ),
]);
