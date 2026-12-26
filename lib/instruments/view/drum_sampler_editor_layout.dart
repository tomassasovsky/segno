import 'package:segno/instruments/view/device_editor_layout.dart';

/// The playback effects, in the order `Effect_Type` stores them.
const _effects = [
  'stretch',
  'loop',
  'pitchEnv',
  'punch',
  'eightBit',
  'fm',
  'ringMod',
  'subOsc',
  'noise',
];

/// The two settings of each of [_effects], shown while it is the one picked.
final List<EditorControl> _effectSettings = [
  for (final (type, settings) in [
    [
      editorSlider(
        'Effect_StretchFactor',
        'stretch',
        2,
        EditorUnit.ratio,
        scale: EditorScale.power,
        curve: 2,
      ),
      editorSlider(
        'Effect_StretchGrainSize',
        'grainSize',
        3,
        EditorUnit.seconds,
        scale: EditorScale.power,
        curve: 2,
      ),
    ],
    [
      editorSlider(
        'Effect_LoopOffset',
        'loopStart',
        2,
        EditorUnit.percent,
        scale: EditorScale.power,
        curve: 2,
      ),
      editorSlider(
        'Effect_LoopLength',
        'loopLength',
        3,
        EditorUnit.seconds,
        scale: EditorScale.power,
        curve: 2,
      ),
    ],
    [
      editorSlider(
        'Effect_PitchEnvelopeAmount',
        'amount',
        2,
        EditorUnit.signedPercent,
        fromMiddle: true,
      ),
      editorSlider(
        'Effect_PitchEnvelopeDecay',
        'decay',
        3,
        EditorUnit.seconds,
        scale: EditorScale.power,
        curve: 3,
      ),
    ],
    [
      editorSlider('Effect_PunchAmount', 'amount', 2, EditorUnit.percent),
      editorSlider(
        'Effect_PunchTime',
        'period',
        3,
        EditorUnit.seconds,
        scale: EditorScale.power,
        curve: 3,
      ),
    ],
    [
      editorSlider(
        'Effect_EightBitResamplingRate',
        'sampleRate',
        2,
        EditorUnit.hertz,
        scale: EditorScale.log,
      ),
      editorSlider(
        'Effect_EightBitFilterDecay',
        'filterDecay',
        3,
        EditorUnit.seconds,
        scale: EditorScale.log,
      ),
    ],
    [
      editorSlider(
        'Effect_FmAmount',
        'amount',
        2,
        EditorUnit.percent,
        scale: EditorScale.power,
        curve: 3,
      ),
      _pitch('Effect_FmFrequency'),
    ],
    [
      editorSlider('Effect_RingModAmount', 'amount', 2, EditorUnit.percent),
      _pitch('Effect_RingModFrequency'),
    ],
    [
      editorSlider('Effect_SubOscAmount', 'amount', 2, EditorUnit.percent),
      _pitch('Effect_SubOscFrequency'),
    ],
    [
      editorSlider('Effect_NoiseAmount', 'amount', 2, EditorUnit.percent),
      _pitch('Effect_NoiseFrequency'),
    ],
  ].indexed)
    for (final setting in settings)
      setting.shownIn((name: 'Effect_Type', values: {type})),
];

/// An effect's frequency: an oscillator's or a noise band's, so it does not
/// read as the filter's cutoff.
EditorControl _pitch(String parameter) => editorSlider(
  parameter,
  'effectHertz',
  3,
  EditorUnit.hertz,
  scale: EditorScale.log,
);

/// Drum Sampler's editor: the part of the sample it plays, its pitch, effect,
/// envelope and output on one tab; the filter and the modulation on another.
final drumSamplerEditorLayout = DeviceEditorLayout([
  EditorTab('sample', [
    EditorRow('playback', [
      editorSlider('Voice_PlaybackStart', 'start', 0, EditorUnit.percent),
      editorSlider('Voice_PlaybackLength', 'length', 1, EditorUnit.percent),
      editorSlider(
        'Voice_Gain',
        'gain',
        2,
        EditorUnit.decibels,
        scale: EditorScale.power,
        curve: 4,
      ),
    ]),
    EditorRow('pitch', [
      editorStepper('Voice_Transpose', 'transpose', 0, EditorUnit.semitones),
      editorSlider(
        'Voice_Detune',
        'detune',
        1,
        EditorUnit.fineSemitones,
        fromMiddle: true,
      ),
    ]),
    EditorRow('effect', [
      editorCheck('Effect_On', 'enabled', 0),
      editorPicker('Effect_Type', 'type', 1, options: namedOptions(_effects)),
      ..._effectSettings,
    ]),
    EditorRow('envelope', [
      editorSelector(
        'Voice_Envelope_Mode',
        'mode',
        0,
        namedOptions(const ['trigger', 'gate']),
      ),
      editorSlider(
        'Voice_Envelope_Attack',
        'attack',
        1,
        EditorUnit.seconds,
        scale: EditorScale.log,
      ),
      editorSlider(
        'Voice_Envelope_Hold',
        'hold',
        2,
        EditorUnit.seconds,
        scale: EditorScale.log,
        // A gate note holds for as long as its key.
        shownWhen: (name: 'Voice_Envelope_Mode', values: const {0}),
      ),
      editorSlider(
        'Voice_Envelope_Decay',
        'decay',
        3,
        EditorUnit.seconds,
        scale: EditorScale.log,
      ),
    ]),
    EditorRow('output', [
      editorSlider(
        'Volume',
        'volume',
        0,
        EditorUnit.decibelValue,
        fromMiddle: true,
      ),
      editorSlider(
        'Voice_VelocityToVolume',
        'velocityToVolume',
        1,
        EditorUnit.percent,
      ),
      editorSlider('Pan', 'pan', 2, EditorUnit.signedPercent, fromMiddle: true),
    ]),
  ]),
  EditorTab('filter', [
    EditorRow('filter', [
      editorCheck('Voice_Filter_On', 'enabled', 0),
      editorSelector(
        'Voice_Filter_Type',
        'type',
        1,
        namedOptions(const ['lp12', 'lp24', 'hp24', 'peak']),
        span: 2,
      ),
      editorSlider(
        'Voice_Filter_Frequency',
        'frequency',
        3,
        EditorUnit.hertz,
        scale: EditorScale.log,
      ),
      editorSlider(
        'Voice_Filter_Resonance',
        'resonance',
        4,
        EditorUnit.percent,
        shownWhen: (name: 'Voice_Filter_Type', values: const {0, 1, 2}),
      ),
      editorSlider(
        'Voice_Filter_PeakGain',
        'gain',
        4,
        EditorUnit.decibels,
        scale: EditorScale.log,
        fromMiddle: true,
        shownWhen: (name: 'Voice_Filter_Type', values: const {3}),
      ),
    ]),
    EditorRow('modulation', [
      editorSelector(
        'Voice_ModulationSource',
        'source',
        0,
        namedOptions(const ['velocity', 'slide']),
      ),
      editorPicker(
        'Voice_ModulationTarget',
        'target',
        1,
        options: namedOptions(const [
          'filterFrequency',
          'attack',
          'hold',
          'decay',
          'effect1',
          'effect2',
        ]),
      ),
      editorSlider(
        'Voice_ModulationAmount',
        'amount',
        2,
        EditorUnit.signedPercent,
        fromMiddle: true,
      ),
    ]),
  ]),
]);
