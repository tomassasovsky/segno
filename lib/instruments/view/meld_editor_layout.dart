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

EditorRow _envelope(String label, String envelope, String sustain) =>
    EditorRow(label, [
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
    ]);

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
    EditorRow('lfo2$engine', [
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
    ]),
  ];
}

/// Meld's editor: its main settings.
final DeviceEditorLayout meldEditorLayout = DeviceEditorLayout([
  EditorTab('oscillators', [for (final e in _engines) ..._oscillator(e)]),
  EditorTab('filters', [for (final e in _engines) _filter(e)]),
  EditorTab('envelopes', [
    for (final e in _engines) ...[
      _envelope('ampEnv$e', '${_prefix(e)}_AmpEnvelope', 'Sustain'),
      _envelope('modEnv$e', '${_prefix(e)}_FilterEnvelope', 'Values_Sustain'),
    ],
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
    EditorRow('glide', [
      for (final (column, e) in _engines.indexed)
        editorSlider(
          '${_prefix(e)}_GlideTime',
          'glide$e',
          column,
          EditorUnit.seconds,
          scale: EditorScale.power,
          curve: 4,
        ),
    ]),
    EditorRow('output', [
      editorSlider('MeldVoice_Drive', 'drive', 0, EditorUnit.percent),
      editorCheck('MeldVoice_LimiterOn', 'limiter', 1),
      editorSlider('Volume', 'volume', 2, EditorUnit.decibels),
    ]),
  ]),
]);
