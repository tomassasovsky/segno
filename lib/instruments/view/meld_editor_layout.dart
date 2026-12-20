import 'package:segno/instruments/view/device_editor_layout.dart';

/// The oscillator types, in the order of `meld_osc.h`.
const _oscillators = [
  'basicShapes',
  'dualBasicShapes',
  'noisyShapes',
  'squareSync',
  'squareFifth',
  'sub',
  'swarmSine',
  'swarmTriangle',
  'swarmSaw',
  'swarmSquare',
  'harmonicFm',
  'foldFm',
  'squelch',
  'simpleFm',
  'chip',
  'shepard',
  'tarp',
  'extratone',
  'noiseLoop',
  'filteredNoise',
  'bitgrunge',
  'crackle',
  'rain',
  'bubble',
  'chord',
];

/// The filter types, in the order of `meld_filter.h`.
const _filters = [
  'svf12',
  'svf24',
  'lowPass',
  'highPass',
  'bandPass',
  'dfm',
  'srf',
  'filther',
  'eqPeak',
  'eqNotch',
  'phaser',
  'redux',
  'vowel',
  'comb',
  'combInverted',
  'plate',
  'membrane',
];

const _engines = ['A', 'B'];

String _prefix(String engine) => 'MeldVoice_Engine$engine';

List<EditorRow> _oscillator(String engine) {
  final e = _prefix(engine);
  return [
    EditorRow('engine$engine', [
      editorCheck('${e}_On', 'enabled', 0),
      editorPicker(
        '${e}_Oscillator_OscillatorType',
        'type',
        1,
        options: namedOptions(_oscillators),
      ),
      editorSlider('${e}_Oscillator_Macro1', 'macro1', 2, EditorUnit.percent),
      editorSlider('${e}_Oscillator_Macro2', 'macro2', 3, EditorUnit.percent),
      editorSlider('${e}_Volume', 'level', 4, EditorUnit.decibelValue),
    ]),
    EditorRow('pitch$engine', [
      editorStepper(
        '${e}_Oscillator_Pitch_TransposeOctaves',
        'octave',
        0,
        EditorUnit.count,
      ),
      editorStepper(
        '${e}_Oscillator_Pitch_Transpose',
        'semitones',
        1,
        EditorUnit.semitones,
      ),
      editorSlider(
        '${e}_Oscillator_Pitch_Detune',
        'detune',
        2,
        EditorUnit.fineSemitones,
      ),
      editorSlider('${e}_ToneFilter', 'tone', 3, EditorUnit.signedPercent),
      editorSlider('${e}_Pan', 'pan', 4, EditorUnit.signedPercent),
    ]),
    EditorRow(
      'osc${engine}Notes',
      const [],
      more: [
        editorCheck('${e}_Oscillator_Pitch_Keytracking', 'keyTracking', 0),
        // Without a scale, as Segno plays it, a degree is a semitone.
        editorStepper(
          '${e}_Oscillator_Pitch_TransposeScaleDegrees',
          'scaleDegrees',
          1,
          EditorUnit.count,
        ),
        editorCheck('${e}_Oscillator_Reset', 'resetPhase', 2),
        editorCheck('${e}_Oscillator_ResetToVoiceOffset', 'resetBySpread', 3),
      ],
    ),
  ];
}

EditorRow _filter(String engine) {
  final filter = '${_prefix(engine)}_Filter';
  return EditorRow('filter$engine', [
    editorCheck('${filter}_On', 'enabled', 0),
    editorPicker(
      '${filter}_FilterType',
      'type',
      1,
      options: namedOptions(_filters),
    ),
    editorSlider(
      '${filter}_Frequency',
      'frequency',
      2,
      EditorUnit.hertz,
      scale: EditorScale.log,
    ),
    editorSlider('${filter}_Macro1', 'macro1', 3, EditorUnit.percent),
    editorSlider('${filter}_Macro2', 'macro2', 4, EditorUnit.percent),
  ]);
}

EditorRow _envelope(String label, String envelope, String sustain) => EditorRow(
  label,
  more: [
    editorPicker(
      '${envelope}_LoopMode',
      'loop',
      4,
      options: namedOptions(const ['off', 'trigger', 'loop', 'adLoop']),
    ),
  ],
  [
    for (final (column, (setting, name)) in [
      ('Times_Attack', 'attack'),
      ('Times_Decay', 'decay'),
      (sustain, 'sustain'),
      ('Times_Release', 'release'),
    ].indexed)
      if (name == 'sustain')
        editorSlider('${envelope}_$setting', name, column, EditorUnit.percent)
      else
        editorSlider(
          '${envelope}_$setting',
          name,
          column,
          EditorUnit.seconds,
          scale: EditorScale.power,
          curve: 5,
        ),
  ],
);

/// The curves of [envelope]'s times, from -100% to +100%.
EditorRow _curves(String label, String envelope) => EditorRow(
  label,
  const [],
  more: [
    for (final (column, (setting, name)) in const [
      ('Attack', 'attackCurve'),
      ('Decay', 'decayCurve'),
      ('Release', 'releaseCurve'),
    ].indexed)
      editorSlider(
        '${envelope}_Slopes_$setting',
        name,
        column,
        EditorUnit.signedPercent,
      ),
  ],
);

/// The levels the modulation envelope of [engine] runs between.
EditorRow _modLevels(String engine) => EditorRow(
  'modEnv${engine}Levels',
  const [],
  more: [
    for (final (column, (setting, name)) in const [
      ('Initial', 'startLevel'),
      ('Peak', 'peakLevel'),
      ('Final', 'endLevel'),
    ].indexed)
      editorSlider(
        '${_prefix(engine)}_FilterEnvelope_Values_$setting',
        name,
        column,
        EditorUnit.percent,
      ),
  ],
);

/// The effects of LFO 1, in the order of `kFxFromUser` in `meld_voice.c`.
const _lfoEffects = [
  'none',
  'offset',
  'attenuverter',
  'gate',
  'skewUnipolar',
  'skewBipolar',
  'unipolarizer',
  'quantizer',
  'sampleHold',
  'smoothSampleHold',
  'clipper',
  'fadeIn',
  'fadeOut',
  'slewDown',
  'slewUp',
  'slewBoth',
  'triggerEnvelope',
  'comparator',
  'scrambler',
];

List<EditorControl> _lfoRate(String lfo, int column) => [
  editorSelector(
    '${lfo}_Sync',
    'rateMode',
    column,
    namedOptions(const ['free', 'sync']),
  ),
  editorSlider(
    '${lfo}_Rate',
    'rate',
    column + 1,
    EditorUnit.hertz,
    scale: EditorScale.log,
    shownWhen: (name: '${lfo}_Sync', values: const {0}),
  ),
  editorPicker(
    '${lfo}_SyncedRate',
    'syncedRate',
    column + 1,
    options: syncedRateOptions(),
    shownWhen: (name: '${lfo}_Sync', values: const {1}),
  ),
];

List<EditorRow> _lfos(String engine) {
  final lfo1 = '${_prefix(engine)}_Lfo1';
  final lfo2 = '${_prefix(engine)}_Lfo2';
  return [
    EditorRow('lfo1$engine', [
      editorPicker(
        '${lfo1}_GeneratorType',
        'type',
        0,
        options: namedOptions(const [
          'basicShapes',
          'ramp',
          'wander',
          'alternate',
          'euclid',
          'pulsate',
        ]),
      ),
      ..._lfoRate(lfo1, 1),
      editorSlider('${lfo1}_GeneratorMacro1', 'macro1', 3, EditorUnit.percent),
      editorSlider('${lfo1}_GeneratorMacro2', 'macro2', 4, EditorUnit.percent),
    ]),
    EditorRow(
      'lfo1${engine}Start',
      const [],
      more: [
        editorCheck('${lfo1}_Retrigger', 'retrigger', 0),
        editorSlider(
          '${lfo1}_PhaseOffset',
          'startPhase',
          1,
          EditorUnit.degrees,
        ),
      ],
    ),
    EditorRow(
      'lfo1Fx$engine',
      const [],
      more: [
        for (final fx in const [1, 2]) ...[
          editorPicker(
            '${lfo1}_Transformer${fx}Type',
            'effect$fx',
            (fx - 1) * 2,
            options: namedOptions(_lfoEffects),
          ),
          editorSlider(
            '${lfo1}_Transformer${fx}Macro',
            'effect${fx}Macro',
            (fx - 1) * 2 + 1,
            EditorUnit.percent,
          ),
        ],
      ],
    ),
    EditorRow(
      'lfo2$engine',
      more: [
        editorCheck('${lfo2}_Retrigger', 'retrigger', 3),
        editorSlider(
          '${lfo2}_PhaseOffset',
          'startPhase',
          4,
          EditorUnit.degrees,
        ),
      ],
      [
        editorPicker(
          '${lfo2}_Waveform',
          'wave',
          0,
          options: namedOptions(const [
            'sine',
            'triangle',
            'sawUp',
            'sawDown',
            'rectangle',
            'random',
          ]),
        ),
        ..._lfoRate(lfo2, 1),
      ],
    ),
  ];
}

/// What gives an amount in Meld's matrix, in the order it stores them, by
/// its [EditorRow.label].
const meldModulationSources = [
  'ampEnvA',
  'modEnvA',
  'lfo1A',
  'lfo1FxA',
  'lfo2A',
  'ampEnvB',
  'modEnvB',
  'lfo1B',
  'lfo1FxB',
  'lfo2B',
  'velocity',
  'key',
  'pitchBend',
  'noteBend',
  'pressure',
  'slide',
  'modWheel',
  'random',
  'spread',
];

/// The sources that move only for MPE controllers, which Segno does not
/// read: an amount a preset has from them can be changed, and no new one is
/// offered.
const meldMpeSources = {'noteBend', 'slide'};

/// The targets of one source, as the modulation tab shows them.
const _modulationRows = [
  (
    'modOscillator',
    [
      ('Oscillator_Pitch_Detune', 'detune'),
      ('Oscillator_Pitch_ContinuousPitchModulation', 'pitch'),
      ('Oscillator_Pitch_QuantizedPitchModulation', 'quantizedPitch'),
      ('Oscillator_Macro1', 'oscMacro1'),
      ('Oscillator_Macro2', 'oscMacro2'),
    ],
  ),
  (
    'modFilter',
    [
      ('Filter_Frequency', 'filterFrequency'),
      ('Filter_Macro1', 'filterMacro1'),
      ('Filter_Macro2', 'filterMacro2'),
      ('ToneFilter', 'tone'),
      ('Pan', 'pan'),
    ],
  ),
  (
    'lfo1',
    [
      ('Lfo1_UnifiedRateModulation', 'lfo1Rate'),
      ('Lfo1_GeneratorMacro1', 'lfo1Macro1'),
      ('Lfo1_GeneratorMacro2', 'lfo1Macro2'),
      ('Lfo1_Transformer1Macro', 'lfo1Effect1'),
      ('Lfo1_Transformer2Macro', 'lfo1Effect2'),
    ],
  ),
  (
    'modAmpEnv',
    [
      ('AmpEnvelope_Times_Attack', 'ampAttack'),
      ('AmpEnvelope_Times_Decay', 'ampDecay'),
      ('AmpEnvelope_Sustain', 'ampSustain'),
      ('AmpEnvelope_Times_Release', 'ampRelease'),
      ('AmpModulation', 'volume'),
    ],
  ),
  (
    'modModEnv',
    [
      ('FilterEnvelope_Times_Attack', 'modAttack'),
      ('FilterEnvelope_Times_Decay', 'modDecay'),
      ('FilterEnvelope_Values_Sustain', 'modSustain'),
      ('FilterEnvelope_Times_Release', 'modRelease'),
      ('Lfo2_UnifiedRateModulation', 'lfo2Rate'),
    ],
  ),
];

/// What [source] (a key of [meldModulationSources]) changes in [engine].
List<EditorRow> meldModulationRows(String engine, String source) {
  final at = meldModulationSources.indexOf(source);
  return [
    for (final (label, targets) in _modulationRows)
      EditorRow(label, [
        for (final (column, (target, name)) in targets.indexed)
          editorSlider(
            'ModulationConnections/${_prefix(engine)}_$target'
            '/ModulationAmounts.$at',
            name,
            column,
            EditorUnit.signedPercent,
            fromMiddle: true,
          ),
      ]),
  ];
}

/// The amounts of [engine] that [shows] picks by their setting, the rows of
/// each source named for it; a source with more than five goes on in rows
/// with no name.
List<EditorRow> meldModulationWhere(
  String engine,
  bool Function(String parameter) shows,
) => [
  for (final source in meldModulationSources)
    if ([
          for (final row in meldModulationRows(engine, source))
            for (final control in row.controls)
              if (shows(control.parameter)) control,
        ]
        case final used)
      for (var from = 0; from < used.length; from += 5)
        EditorRow(from == 0 ? source : '', [
          for (final (column, control) in used.skip(from).take(5).indexed)
            editorSlider(
              control.parameter,
              control.label,
              column,
              control.unit,
              fromMiddle: true,
            ),
        ]),
];

/// Meld's editor. The settings that follow a scale are stored without
/// effect (Segno sends no scale), and not shown.
final DeviceEditorLayout meldEditorLayout = DeviceEditorLayout([
  EditorTab('oscillators', [for (final e in _engines) ..._oscillator(e)]),
  EditorTab('filters', [for (final e in _engines) _filter(e)]),
  EditorTab('envelopes', [
    for (final e in _engines) ...[
      _envelope('ampEnv$e', '${_prefix(e)}_AmpEnvelope', 'Sustain'),
      _curves('ampEnv${e}Curves', '${_prefix(e)}_AmpEnvelope'),
      _envelope('modEnv$e', '${_prefix(e)}_FilterEnvelope', 'Values_Sustain'),
      _modLevels(e),
      _curves('modEnv${e}Curves', '${_prefix(e)}_FilterEnvelope'),
    ],
    EditorRow(
      'bothEngines',
      const [],
      more: [
        editorCheck('MeldVoice_LinkAmpEnvelopes', 'linkEnvelopes', 0),
        editorCheck('MeldVoice_LegacyEnvLoopBehaviour', 'releaseEndsLoop', 1),
      ],
    ),
  ]),
  EditorTab('lfos', [for (final e in _engines) ..._lfos(e)]),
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
        options: (_) => const ['2', '3', '4', '5', '6', '8', '12'],
      ),
      editorSelector('UnisonVoices', 'unison', 2, (_) => const ['1', '2', '3']),
      editorSlider(
        'MeldVoice_VoiceSpreadAmount',
        'spread',
        3,
        EditorUnit.percent,
      ),
      editorCheck('MonoLegato', 'legato', 4),
    ]),
    EditorRow(
      'glide',
      more: [
        for (final (i, e) in _engines.indexed)
          editorSelector(
            '${_prefix(e)}_GlideMode',
            'glideMode$e',
            i + 2,
            namedOptions(const ['portamento', 'glissando']),
          ),
        editorSlider(
          'MeldVoice_EngineBDelay',
          'delayB',
          4,
          EditorUnit.seconds,
          scale: EditorScale.power,
          curve: 4,
        ),
      ],
      [
        for (final (column, e) in _engines.indexed)
          editorSlider(
            '${_prefix(e)}_GlideTime',
            'glide$e',
            column,
            EditorUnit.seconds,
            scale: EditorScale.power,
            curve: 4,
          ),
      ],
    ),
    EditorRow('output', [
      editorSlider('MeldVoice_Drive', 'drive', 0, EditorUnit.percent),
      editorCheck('MeldVoice_LimiterOn', 'limiter', 1),
      editorSlider('Volume', 'volume', 2, EditorUnit.decibels),
    ]),
  ]),
  EditorTab('modulation', [
    for (final e in _engines)
      for (final source in meldModulationSources)
        ...meldModulationRows(e, source),
  ], panel: EditorTabPanel.modulation),
]);
