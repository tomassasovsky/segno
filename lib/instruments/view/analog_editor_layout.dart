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

/// The filters' drives.
const _drives = [
  'none',
  'symmetric1',
  'symmetric2',
  'symmetric3',
  'asymmetric1',
  'asymmetric2',
  'asymmetric3',
];

/// What a chain offers the pressure, in the order `voice_run` of
/// `analog_voice.c` reads its matrix.
const _chainTargets = [
  'pitch',
  'lfoToPitch',
  'pitchEnvelope',
  'pulseWidth',
  'lfoToWidth',
  'subLevel',
  'syncRatio',
  'oscLevel',
  'oscBalance',
  'filterFrequency',
  'lfoToFrequency',
  'envToFrequency',
  'resonance',
  'lfoToResonance',
  'envToResonance',
  'ampLevel',
  'lfoToLevel',
  'pan',
  'lfoToPan',
  'lfoRate',
];

/// The pressure's targets.
List<String> _pressureTargets(AppLocalizations l10n) => [
  for (final target in const [
    'none',
    'vibratoAmount',
    'vibratoRate',
    'unisonDetune',
    'noiseLevel',
    'noiseBalance',
    'noiseColor',
  ])
    l10n.deviceEditorOption(target),
  for (final chain in const [1, 2])
    for (final target in _chainTargets)
      '$chain · ${l10n.deviceEditorPressureTarget(target)}',
];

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

/// When the LFO named with [prefix] starts after a note, from [column].
List<EditorControl> analogLfoStart(String prefix, int column) => [
  editorSlider(
    '${prefix}Delay',
    'delay',
    column,
    EditorUnit.seconds,
    knob: const EditorKnob(0.2, 5, offAtZero: true),
  ),
  editorSlider(
    '${prefix}FadeIn',
    'fadeIn',
    column + 1,
    EditorUnit.seconds,
    knob: const EditorKnob(0.2, 5),
  ),
];

/// What More settings adds to the voices row of Analog and Tension.
List<EditorControl> analogVoicesMore() => [
  editorSelector(
    'KeyboardPriority',
    'notePriority',
    2,
    namedOptions(const ['high', 'low', 'last']),
  ),
  editorSlider('KeyboardStretch', 'stretch', 3, EditorUnit.percentFromMiddle),
  editorSlider('KeyboardError', 'tuningError', 4, EditorUnit.percent),
];

/// The unison and glide settings Analog and Tension share. [glideMode] picks
/// between a glide of a constant time and one longer for a longer jump,
/// which the two store under different names.
List<EditorRow> analogVoiceRows(EditorControl glideMode) => [
  EditorRow(
    'unison',
    [
      editorCheck('KeyboardUnisonToggle', 'enabled', 0),
      editorSelector(
        'KeyboardUnison',
        'voiceCount',
        1,
        (_) => const ['2', '4'],
      ),
      editorSlider('KeyboardDetune', 'detune', 2, EditorUnit.percent),
    ],
    more: [editorSlider('KeyboardUnisonDelay', 'delay', 3, EditorUnit.percent)],
  ),
  EditorRow(
    'glide',
    [
      editorCheck('PortamentoToggle', 'enabled', 0),
      editorSlider('PortamentoTime', 'period', 1, EditorUnit.percent),
    ],
    more: [glideMode, editorCheck('PortamentoLegato', 'legato', 3)],
  ),
];

/// The vibrato's delay and fade-in.
const _vibratoTime = EditorKnob(0.05, 5, offAtZero: true);

/// The vibrato of Analog and Tension, shown with More settings.
List<EditorRow> analogVibratoRows() => [
  EditorRow(
    'vibrato',
    const [],
    more: [
      editorCheck('VibratoToggle', 'enabled', 0),
      editorSlider(
        'VibratoSpeed',
        'rate',
        1,
        EditorUnit.hertz,
        knob: const EditorKnob(0.25, 10, linear: true),
      ),
      editorSlider('VibratoAmount', 'amount', 2, EditorUnit.percent),
      editorSlider('VibratoModWheel', 'modWheel', 3, EditorUnit.percent),
      editorSlider('VibratoError', 'variation', 4, EditorUnit.percent),
    ],
  ),
  EditorRow(
    'vibratoStart',
    const [],
    more: [
      editorSlider(
        'VibratoDelay',
        'delay',
        0,
        EditorUnit.seconds,
        knob: _vibratoTime,
      ),
      editorSlider(
        'VibratoFadeIn',
        'fadeIn',
        1,
        EditorUnit.seconds,
        knob: _vibratoTime,
      ),
    ],
  ),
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

/// An amount, -100 % to +100 %.
EditorControl _amount(String parameter, String label, int column) =>
    editorSlider(parameter, label, column, EditorUnit.signedPercent);

/// The rest of oscillator [n].
List<EditorRow> _oscillatorMore(int n) {
  final oscillator = 'SignalChain$n/Oscillator';
  return [
    EditorRow(
      'osc${n}Shape',
      const [],
      more: [
        editorCheck('${oscillator}Toggle', 'enabled', 0),
        editorSlider(
          '${oscillator}PulseWidth',
          'pulseWidth',
          1,
          EditorUnit.percent,
        ),
        editorSelector(
          '${oscillator}Mode',
          'subSync',
          2,
          namedOptions(const ['sub', 'sync']),
        ),
        editorSlider(
          '${oscillator}SubAmount',
          'subSyncAmount',
          3,
          EditorUnit.percent,
        ),
        editorSlider(
          '${oscillator}Balance',
          'toFilter1',
          4,
          EditorUnit.percent,
        ),
      ],
    ),
    EditorRow(
      'osc${n}Pitch',
      const [],
      more: [
        _amount('${oscillator}EnvAmount', 'envelopeAmount', 0),
        editorSlider(
          '${oscillator}EnvTime',
          'envelopeTime',
          1,
          EditorUnit.seconds,
          knob: const EditorKnob(0.01, 10),
        ),
        _amount('${oscillator}LFOModPitch', 'lfoToPitch', 2),
        _amount('${oscillator}LFOModPW', 'lfoToWidth', 3),
        editorSlider(
          '${oscillator}Modulation1',
          'keyTracking',
          4,
          EditorUnit.percentFromMiddle,
        ),
      ],
    ),
  ];
}

/// The rest of filter [n], then its amplifier.
List<EditorRow> _filterMore(int n) {
  final chain = 'SignalChain$n';
  return [
    EditorRow(
      'filter${n}Amounts',
      const [],
      more: [
        _amount('$chain/FilterKbdCutoffMod', 'frequencyByKey', 0),
        _amount('$chain/FilterKbdQMod', 'resonanceByKey', 1),
        _amount('$chain/FilterEnvQMod', 'envToResonance', 2),
        _amount('$chain/FilterLFOQMod', 'lfoToResonance', 3),
      ],
    ),
    EditorRow(
      'filter${n}Drive',
      const [],
      more: [
        editorCheck('$chain/FilterToggle', 'enabled', 0),
        editorPicker(
          '$chain/FilterDrive',
          'drive',
          1,
          options: namedOptions(_drives),
        ),
        if (n == 1)
          editorSlider(
            '$chain/FilterToFilter2',
            'toFilter2',
            2,
            EditorUnit.percent,
          )
        else
          editorCheck('$chain/FilterControllee', 'followFilter1', 2),
      ],
    ),
    EditorRow(
      'amp$n',
      const [],
      more: [
        editorCheck('$chain/AmplifierToggle', 'enabled', 0),
        editorSlider('$chain/AmplifierLevel', 'level', 1, EditorUnit.percent),
        _amount('$chain/AmplifierKbdAmpMod', 'levelByKey', 2),
        _amount('$chain/AmplifierLFOAmpMod', 'lfoToLevel', 3),
      ],
    ),
    EditorRow(
      'amp${n}Pan',
      const [],
      more: [
        editorSlider(
          '$chain/AmplifierPan',
          'pan',
          0,
          EditorUnit.percentFromMiddle,
        ),
        _amount('$chain/AmplifierKbdPanMod', 'panByKey', 1),
        _amount('$chain/AmplifierLFOPanMod', 'lfoToPan', 2),
        _amount('$chain/AmplifierEnvPanMod', 'envToPan', 3),
      ],
    ),
  ];
}

/// The rest of the envelope [label] names.
EditorRow _envelopeMore(String label, String envelope) => EditorRow(
  '${label}Loop',
  const [],
  more: [
    editorPicker(
      '$envelope/Loop',
      'loop',
      0,
      options: (l10n) => [
        l10n.deviceEditorOption('none'),
        'AD-R',
        'ADR-R',
        'ADS-AR',
      ],
    ),
    editorSlider(
      '$envelope/AttackMod',
      'attackByVelocity',
      1,
      EditorUnit.percent,
    ),
    editorSlider('$envelope/AmpMod', 'amountByVelocity', 2, EditorUnit.percent),
    editorCheck('$envelope/FreeRun', 'freeRun', 3),
    editorCheck('$envelope/Legato', 'legato', 4),
  ],
);

EditorRow _envelope(String label, String envelope) => EditorRow(
  label,
  [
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
  ],
  more: [
    editorSlider(
      '$envelope/SustainTime',
      'sustainTime',
      4,
      EditorUnit.seconds,
      knob: const EditorKnob(0.1, 1000),
    ),
  ],
);

/// The rest of LFO [n].
EditorRow _lfoMore(int n) {
  final lfo = 'SignalChain$n/LFO';
  return EditorRow(
    'lfo${n}Notes',
    const [],
    more: [
      editorCheck('${lfo}GateReset', 'retrigger', 0),
      editorSlider('${lfo}Phase', 'startPhase', 1, EditorUnit.percent),
      ...analogLfoStart(lfo, 2),
      editorSlider('${lfo}PulseWidth', 'pulseWidth', 4, EditorUnit.percent),
    ],
  );
}

/// The four envelopes: their row names and where they are stored.
const _envelopes = [
  ('filterEnv1', 'SignalChain1/Envelope.0'),
  ('ampEnv1', 'SignalChain1/Envelope.1'),
  ('filterEnv2', 'SignalChain2/Envelope.0'),
  ('ampEnv2', 'SignalChain2/Envelope.1'),
];

/// Analog's editor. The settings of MPE notes change nothing the device
/// plays: they are kept as stored and not shown.
final DeviceEditorLayout analogEditorLayout = DeviceEditorLayout([
  EditorTab('oscillators', [
    _oscillator(1),
    ..._oscillatorMore(1),
    _oscillator(2),
    ..._oscillatorMore(2),
    EditorRow(
      'noise',
      [
        editorCheck('NoiseToggle', 'enabled', 0),
        editorSlider(
          'NoiseColor',
          'color',
          1,
          EditorUnit.hertz,
          knob: const EditorKnob(20, 22000),
        ),
        editorSlider('NoiseLevel', 'level', 2, EditorUnit.percent),
      ],
      more: [editorSlider('NoiseBalance', 'toFilter1', 3, EditorUnit.percent)],
    ),
  ]),
  EditorTab('filters', [
    _filter(1),
    ..._filterMore(1),
    _filter(2),
    ..._filterMore(2),
  ]),
  EditorTab('envelopes', [
    for (final (label, envelope) in _envelopes) ...[
      _envelope(label, envelope),
      _envelopeMore(label, envelope),
    ],
    EditorRow(
      'exponential',
      const [],
      more: [
        for (final (column, (label, envelope)) in _envelopes.indexed)
          editorCheck('$envelope/ExponentialSlope', label, column),
      ],
    ),
  ]),
  EditorTab('lfos', [
    analogLfoRow('lfo1', 'SignalChain1/LFO'),
    _lfoMore(1),
    analogLfoRow('lfo2', 'SignalChain2/LFO'),
    _lfoMore(2),
  ]),
  EditorTab('voice', [
    EditorRow('voices', [
      editorSlider('Volume', 'volume', 0, EditorUnit.percent),
      editorPicker('Polyphony', 'voiceCount', 1, options: analogVoiceCounts),
    ], more: analogVoicesMore()),
    ...analogVoiceRows(
      editorSelector(
        'PortamentoMode',
        'glideTime',
        2,
        namedOptions(const ['scaled', 'constant']),
      ),
    ),
    EditorRow(
      'pitch',
      [
        editorStepper('Octave', 'octave', 0, EditorUnit.count),
        editorStepper('Transpose', 'transpose', 1, EditorUnit.semitones),
        editorSlider(
          'KeyboardFineTune',
          'detune',
          2,
          EditorUnit.centsFromMiddle,
        ),
      ],
      more: [
        editorSlider(
          'PitchBendRange',
          'pitchBendRange',
          3,
          EditorUnit.octavesInSemitones,
        ),
      ],
    ),
    ...analogVibratoRows(),
    EditorRow(
      'pressure',
      const [],
      more: [
        for (final (column, n) in const [(0, 1), (2, 2)]) ...[
          editorPicker(
            'ChannelPressureTarget$n',
            'target',
            column,
            options: _pressureTargets,
          ),
          _amount('ChannelPressureAmount$n', 'amount', column + 1),
        ],
      ],
    ),
  ]),
]);
