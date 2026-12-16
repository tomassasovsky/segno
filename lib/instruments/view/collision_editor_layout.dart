import 'package:segno/instruments/view/device_editor_layout.dart';

EditorTab _resonator(int n) {
  final r = 'Resonator$n';
  return EditorTab('resonator$n', [
    EditorRow('resonator', [
      editorCheck('$r/OnOff', 'enabled', 0),
      editorPicker(
        '$r/Type',
        'type',
        1,
        options: namedOptions(const [
          'beam',
          'marimba',
          'string',
          'membrane',
          'plate',
          'pipe',
          'tube',
        ]),
      ),
      editorStepper('$r/Transpose', 'transpose', 2, EditorUnit.semitones),
      editorSlider('$r/FineTranspose', 'detune', 3, EditorUnit.cents),
      editorSlider('$r/Volume', 'volume', 4, EditorUnit.percent),
    ]),
    EditorRow('ring', [
      editorSlider('$r/Decay', 'decay', 0, EditorUnit.percent),
      editorSlider(
        '$r/DecayOnNoteOff',
        'releaseDamping',
        1,
        EditorUnit.percent,
      ),
      editorSlider('$r/Damp', 'material', 2, EditorUnit.signedPercent),
      editorSlider('$r/AmpFreq', 'brightness', 3, EditorUnit.signedPercent),
      editorSlider(
        '$r/Inharmonics',
        'inharmonicity',
        4,
        EditorUnit.signedPercent,
      ),
    ]),
    EditorRow('body', [
      editorSlider('$r/Radius', 'radius', 0, EditorUnit.percent),
      editorSlider('$r/TubeOpening', 'opening', 1, EditorUnit.percent),
      editorSlider('$r/Ratio', 'ratio', 2, EditorUnit.percent),
      editorSlider('$r/HitX', 'position', 3, EditorUnit.percent),
      editorSlider('$r/Pan', 'pan', 4, EditorUnit.signedPercent),
    ]),
  ]);
}

/// `LE_COLLISION_L_SHAPE`: a sample and hold, then a random ramp, last.
const _lfoShapes = [
  'sine',
  'square',
  'triangle',
  'sawUp',
  'sawDown',
  'randomSteps',
  'randomSmooth',
];

EditorRow _lfo(int n) {
  final lfo = 'Lfo$n';
  return EditorRow('lfo$n', [
    editorCheck('$lfo/OnOff', 'enabled', 0),
    editorPicker('$lfo/Type', 'shape', 1, options: namedOptions(_lfoShapes)),
    editorSelector(
      '$lfo/Sync',
      'rateMode',
      2,
      namedOptions(const ['free', 'sync']),
    ),
    editorSlider(
      '$lfo/Rate',
      'rate',
      3,
      EditorUnit.hertz,
      knob: const EditorKnob(0.01, 10),
      shownWhen: (name: '$lfo/Sync', values: const {0}),
    ),
    editorPicker(
      '$lfo/SyncRate',
      'syncedRate',
      3,
      options: syncedRateOptions(),
      shownWhen: (name: '$lfo/Sync', values: const {1}),
    ),
    editorSlider('$lfo/Amount', 'amount', 4, EditorUnit.percent),
  ]);
}

/// Collision's editor: its main settings.
final DeviceEditorLayout collisionEditorLayout = DeviceEditorLayout([
  EditorTab('exciters', [
    EditorRow('mallet', [
      editorCheck('Mallet/OnOff', 'enabled', 0),
      editorSlider('Mallet/Volume', 'volume', 1, EditorUnit.percent),
      editorSlider('Mallet/Stiffness', 'stiffness', 2, EditorUnit.percent),
      editorSlider('Mallet/NoiseAmount', 'noise', 3, EditorUnit.percent),
      editorSlider('Mallet/NoiseColor', 'color', 4, EditorUnit.percent),
    ]),
    EditorRow('noise', [
      editorCheck('Noise/OnOff', 'enabled', 0),
      editorSlider('Noise/Volume', 'volume', 1, EditorUnit.percent),
      editorPicker(
        'Noise/FilterType',
        'type',
        2,
        options: namedOptions(const [
          'lowPass',
          'highPass',
          'bandPass',
          'lowHighPass',
        ]),
      ),
      editorSlider(
        'Noise/Freq',
        'frequency',
        3,
        EditorUnit.hertz,
        knob: const EditorKnob(50, 18000),
      ),
      editorSlider('Noise/Q', 'resonance', 4, EditorUnit.percent),
    ]),
    EditorRow('noiseEnv', [
      editorSlider(
        'Noise/Attack',
        'attack',
        0,
        EditorUnit.seconds,
        knob: const EditorKnob(0.0005, 20),
      ),
      editorSlider(
        'Noise/Decay',
        'decay',
        1,
        EditorUnit.seconds,
        knob: const EditorKnob(0.002, 60),
      ),
      editorSlider('Noise/Sustain', 'sustain', 2, EditorUnit.percent),
      editorSlider(
        'Noise/Release',
        'release',
        3,
        EditorUnit.seconds,
        knob: const EditorKnob(0.002, 60),
      ),
    ]),
  ]),
  _resonator(1),
  _resonator(2),
  EditorTab('lfos', [_lfo(1), _lfo(2)]),
  EditorTab('voice', [
    EditorRow('voices', [
      editorSlider('Volume', 'volume', 0, EditorUnit.percent),
      editorPicker(
        'Polyphony',
        'voiceCount',
        1,
        options: (l10n) => [
          l10n.deviceEditorOption('mono'),
          for (var pairs = 1; pairs <= 8; pairs++) '${2 * pairs}',
        ],
      ),
      editorSelector(
        'ResonatorOrder',
        'resonators',
        2,
        (_) => const ['1 > 2', '1 + 2'],
      ),
    ]),
    EditorRow('pitch', [
      editorStepper(
        'PitchBendRange',
        'pitchBendRange',
        0,
        EditorUnit.semitones,
      ),
    ]),
  ]),
]);
