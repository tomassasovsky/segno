import 'package:segno/instruments/view/device_editor_layout.dart';

/// What a key or a velocity adds to a setting.
EditorControl _amount(String parameter, String label, int column) =>
    editorSlider(parameter, label, column, EditorUnit.amount);

/// The targets of the LFOs, the pitch bend, the mod wheel and the pressure
/// (`LE_COLLISION_D_*`). An LFO reaches all but the last.
const _targets = [
  'none',
  'malletStiffness',
  'noiseFrequency',
  'noiseVolume',
  'res1Pitch',
  'res1Position',
  'res1Pan',
  'res1Opening',
  'res2Input',
  'res2Pitch',
  'res2Position',
  'res2Pan',
  'res2Opening',
  'volume',
  'lfo1Rate',
  'lfo1Amount',
  'lfo2Rate',
  'lfo2Amount',
];

/// The target and amount of [source], from [column].
List<EditorControl> _target(
  String source,
  int column, {
  List<String> targets = _targets,
}) => [
  editorPicker(
    '$source/Target',
    'target',
    column,
    options: namedOptions(targets),
  ),
  _amount('$source/Amount', 'amount', column + 1),
];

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
    EditorRow(
      'pitchEnv',
      const [],
      more: [
        editorSlider(
          '$r/StartTranspose',
          'amount',
          0,
          EditorUnit.octavesInSemitones,
        ),
        _amount('$r/VelToStartTranspose', 'velocity', 1),
        editorSlider(
          '$r/StartTime',
          'period',
          2,
          EditorUnit.seconds,
          knob: const EditorKnob(0.001, 10),
        ),
        _amount('$r/KeyToTranspose', 'pitchByKey', 3),
      ],
    ),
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
    EditorRow(
      'ringKey',
      const [],
      more: [
        _amount('$r/KeyToDecay', 'decay', 0),
        _amount('$r/KeyToDamp', 'material', 2),
      ],
    ),
    EditorRow(
      'ringVelocity',
      const [],
      more: [
        _amount('$r/VelToDecay', 'decay', 0),
        _amount('$r/VelToDamp', 'material', 2),
        _amount('$r/VelToInharmonics', 'inharmonicity', 4),
      ],
    ),
    EditorRow('body', [
      editorSlider('$r/Radius', 'radius', 0, EditorUnit.percent),
      editorSlider('$r/TubeOpening', 'opening', 1, EditorUnit.percent),
      editorSlider('$r/Ratio', 'ratio', 2, EditorUnit.percent),
      editorSlider('$r/HitX', 'position', 3, EditorUnit.percent),
      editorSlider('$r/Pan', 'pan', 4, EditorUnit.signedPercent),
    ]),
    EditorRow(
      'bodyKey',
      const [],
      more: [
        _amount('$r/KeyToRadius', 'radius', 0),
        _amount('$r/KeyToPan', 'pan', 4),
      ],
    ),
    EditorRow(
      'bodyVelocity',
      const [],
      more: [
        _amount('$r/VelToRadius', 'radius', 0),
        _amount('$r/VelToTubeOpening', 'opening', 1),
      ],
    ),
    EditorRow(
      'listening',
      const [],
      more: [
        editorSlider('$r/ListeningXL', 'left', 0, EditorUnit.percent),
        editorSlider('$r/ListeningXR', 'right', 1, EditorUnit.percent),
        editorSlider('$r/Bleed', 'bleed', 2, EditorUnit.percent),
        editorSlider(
          '$r/RandomToHitX',
          'randomPosition',
          3,
          EditorUnit.percent,
        ),
        editorSelector(
          '$r/Quality',
          'modes',
          4,
          (_) => const ['4', '16', '30', '70'],
        ),
      ],
    ),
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

List<EditorRow> _lfo(int n) {
  final lfo = 'Lfo$n';
  final targets = _targets.sublist(0, _targets.length - 1);
  return [
    EditorRow('lfo$n', [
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
    ]),
    EditorRow(
      'lfo${n}Notes',
      const [],
      more: [
        editorCheck('$lfo/Retrigger', 'retrigger', 0),
        editorSlider('$lfo/Phase', 'startPhase', 1, EditorUnit.degrees),
        _amount('$lfo/KeyToRate', 'rateByKey', 3),
        _amount('$lfo/VelToAmount', 'amountByVelocity', 4),
      ],
    ),
    EditorRow(
      'lfo${n}Targets',
      const [],
      more: [
        ..._target('$lfo/Target1', 0, targets: targets),
        ..._target('$lfo/Target2', 2, targets: targets),
      ],
    ),
  ];
}

/// Collision's editor. The settings of MPE notes change nothing the device
/// plays: they are kept as stored and not shown.
final DeviceEditorLayout collisionEditorLayout = DeviceEditorLayout([
  EditorTab('exciters', [
    EditorRow('mallet', [
      editorCheck('Mallet/OnOff', 'enabled', 0),
      editorSlider('Mallet/Volume', 'volume', 1, EditorUnit.percent),
      editorSlider('Mallet/Stiffness', 'stiffness', 2, EditorUnit.percent),
      editorSlider('Mallet/NoiseAmount', 'noise', 3, EditorUnit.percent),
      editorSlider('Mallet/NoiseColor', 'color', 4, EditorUnit.percent),
    ]),
    EditorRow(
      'malletKey',
      const [],
      more: [
        _amount('Mallet/KeyToVolume', 'volume', 1),
        _amount('Mallet/KeyToStiffness', 'stiffness', 2),
        _amount('Mallet/KeyToNoiseAmount', 'noise', 3),
      ],
    ),
    EditorRow(
      'malletVelocity',
      const [],
      more: [
        _amount('Mallet/VelToVolume', 'volume', 1),
        _amount('Mallet/VelToStiffness', 'stiffness', 2),
        _amount('Mallet/VelToNoiseAmount', 'noise', 3),
      ],
    ),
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
    EditorRow(
      'noiseKey',
      const [],
      more: [
        _amount('Noise/KeyToVolume', 'volume', 1),
        _amount('Noise/KeyToFreq', 'frequency', 3),
      ],
    ),
    EditorRow(
      'noiseVelocity',
      const [],
      more: [
        _amount('Noise/VelToVolume', 'volume', 1),
        _amount('Noise/VelToFreq', 'frequency', 3),
      ],
    ),
    EditorRow(
      'noiseEnv',
      [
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
      ],
      more: [_amount('Noise/EnvToFreq', 'envToFrequency', 4)],
    ),
  ]),
  _resonator(1),
  _resonator(2),
  EditorTab('lfos', [..._lfo(1), ..._lfo(2)]),
  EditorTab('voice', [
    EditorRow(
      'voices',
      [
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
      ],
      more: [editorCheck('Retrigger', 'retrigger', 3)],
    ),
    EditorRow('pitch', [
      editorStepper(
        'PitchBendRange',
        'pitchBendRange',
        0,
        EditorUnit.semitones,
      ),
    ], more: _target('PitchBendTarget1', 1)),
    EditorRow(
      'modWheel',
      const [],
      more: [
        ..._target('ModWheelTarget1', 0),
        ..._target('ModWheelTarget2', 2),
      ],
    ),
    EditorRow(
      'pressure',
      const [],
      more: [
        ..._target('ChannelPressureTarget1', 0),
        ..._target('ChannelPressureTarget2', 2),
      ],
    ),
  ]),
]);
