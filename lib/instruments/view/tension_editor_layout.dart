import 'package:segno/instruments/view/analog_editor_layout.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';

/// An amount a key or a velocity adds to a setting, -100 % to +100 %.
EditorControl _amount(String parameter, String label, int column) =>
    editorSlider(parameter, label, column, EditorUnit.signedPercent);

/// The vibrato's delay and fade-in.
const _vibratoTime = EditorKnob(0.05, 5, offAtZero: true);

final List<EditorRow> _analogVoiceRows = analogVoiceRows();

/// Tension's editor. The filter, the LFO, unison and glide are Analog's.
/// The settings of MPE notes change nothing the device plays: they are kept
/// as stored and not shown.
final DeviceEditorLayout tensionEditorLayout = DeviceEditorLayout([
  EditorTab('exciter', [
    EditorRow('exciter', [
      editorCheck('ExcitatorToggle', 'enabled', 0),
      editorPicker(
        'ExcitatorType',
        'type',
        1,
        options: namedOptions(const [
          'bow',
          'hammer',
          'bouncingHammer',
          'plectrum',
        ]),
      ),
      editorSlider('ExcitatorParameterX', 'strength', 2, EditorUnit.percent),
      editorSlider('ExcitatorStiffness', 'stiffness', 3, EditorUnit.percent),
      editorSlider('ExcitatorVelocity', 'speed', 4, EditorUnit.percent),
    ]),
    EditorRow(
      'exciterKey',
      const [],
      more: [
        _amount('ExcitatorParameterXKbdMod', 'strength', 2),
        _amount('ExcitatorStiffnessKbdMod', 'stiffness', 3),
        _amount('ExcitatorVelocityKbdMod', 'speed', 4),
      ],
    ),
    EditorRow(
      'exciterVelocity',
      const [],
      more: [
        _amount('ExcitatorParameterXVelMod', 'strength', 2),
        _amount('ExcitatorStiffnessVelMod', 'stiffness', 3),
        _amount('ExcitatorVelocityVelMod', 'speed', 4),
      ],
    ),
    EditorRow(
      'contact',
      [
        editorSlider('GeoExcitatorPosition', 'position', 0, EditorUnit.percent),
        editorSlider('ExcitatorDamping', 'damping', 1, EditorUnit.percent),
      ],
      more: [
        editorCheck('GeoExcitatorAbsolute', 'fixedPosition', 2),
        _amount('GeoExcitatorKbdModulation', 'positionByKey', 3),
        _amount('GeoExcitatorVelModulation', 'positionByVelocity', 4),
      ],
    ),
    EditorRow('pickup', [
      editorCheck('PickupToggle', 'enabled', 0),
      editorSlider('PickupPosition', 'position', 1, EditorUnit.percent),
    ]),
  ]),
  EditorTab('string', [
    EditorRow('string', [
      editorSlider('StringDecay', 'decay', 0, EditorUnit.percent),
      editorSlider('StringDecayRatio', 'releaseRatio', 1, EditorUnit.percent),
      editorSlider('StringDamping', 'damping', 2, EditorUnit.percent),
      editorSlider(
        'StringInharmonicity',
        'inharmonicity',
        3,
        EditorUnit.percent,
      ),
    ]),
    EditorRow(
      'stringKey',
      const [],
      more: [
        _amount('StringDecayKbdMod', 'decay', 0),
        _amount('StringDampingKbdMod', 'damping', 2),
      ],
    ),
    EditorRow('finger', [
      editorCheck('TerminationToggle', 'enabled', 0),
      editorSlider('TerminationFingerForce', 'force', 1, EditorUnit.percent),
      editorSlider(
        'TerminationFingerStiffness',
        'stiffness',
        2,
        EditorUnit.percent,
      ),
      editorSlider(
        'TerminationFretStiffness',
        'fretStiffness',
        3,
        EditorUnit.percent,
      ),
    ]),
    EditorRow(
      'fingerForce',
      const [],
      more: [
        _amount('TerminationFingerForceKbdMod', 'keyboard', 1),
        _amount('TerminationFingerForceVelMod', 'velocity', 2),
      ],
    ),
    EditorRow('damper', [
      editorCheck('DamperToggle', 'enabled', 0),
      editorSlider('DamperMass', 'mass', 1, EditorUnit.percent),
      editorSlider('DamperStiffness', 'stiffness', 2, EditorUnit.percent),
      editorSlider('DamperVelocity', 'speed', 3, EditorUnit.percent),
      editorSlider('GeoDamperPosition', 'position', 4, EditorUnit.percent),
    ]),
    EditorRow(
      'damperKey',
      const [],
      more: [
        _amount('DamperMassKbdMod', 'mass', 1),
        _amount('DamperStiffnessKbdMod', 'stiffness', 2),
        _amount('DamperVelocityKbdMod', 'speed', 3),
        _amount('GeoDamperKbdModulation', 'position', 4),
      ],
    ),
    EditorRow(
      'damperContact',
      const [],
      more: [
        editorCheck('DamperGated', 'gated', 0),
        editorSlider('DamperDamping', 'damping', 1, EditorUnit.percent),
        editorCheck('GeoDamperAbsolute', 'fixedPosition', 3),
        _amount('GeoDamperVelModulation', 'positionByVelocity', 4),
      ],
    ),
  ]),
  EditorTab('filter', [
    EditorRow('filter', [
      editorCheck('FilterToggle', 'enabled', 0),
      editorPicker(
        'FilterType',
        'type',
        1,
        options: namedOptions(analogFilters),
      ),
      editorSlider(
        'FilterCutoffFrequency',
        'frequency',
        2,
        EditorUnit.hertz,
        knob: analogCutoff,
      ),
      editorSlider('FilterQFactor', 'resonance', 3, EditorUnit.percent),
    ]),
    EditorRow(
      'filterKey',
      const [],
      more: [
        _amount('FilterCutoffFrequencyKbdMod', 'frequency', 2),
        _amount('FilterQFactorKbdMod', 'resonance', 3),
      ],
    ),
    EditorRow(
      'modulation',
      [
        editorSlider(
          'FilterCutoffFrequencyEnvMod',
          'envToFrequency',
          0,
          EditorUnit.signedPercent,
        ),
        editorSlider(
          'FilterCutoffFrequencyLFOMod',
          'lfoToFrequency',
          1,
          EditorUnit.signedPercent,
        ),
      ],
      more: [
        _amount('FilterQFactorEnvMod', 'envToResonance', 2),
        _amount('FilterQFactorLFOMod', 'lfoToResonance', 3),
      ],
    ),
    EditorRow('envelope', [
      editorCheck('FilterEnvelopeToggle', 'enabled', 0),
      editorSlider(
        'FilterEnvelopeAttack',
        'attack',
        1,
        EditorUnit.seconds,
        knob: analogEnvelopeTime,
      ),
      editorSlider(
        'FilterEnvelopeDecay',
        'decay',
        2,
        EditorUnit.seconds,
        knob: analogEnvelopeTime,
      ),
      editorSlider('FilterEnvelopeSustain', 'sustain', 3, EditorUnit.percent),
      editorSlider(
        'FilterEnvelopeRelease',
        'release',
        4,
        EditorUnit.seconds,
        knob: analogEnvelopeTime,
      ),
    ]),
    EditorRow(
      'envelopeVelocity',
      const [],
      more: [
        editorSlider(
          'FilterEnvelopeAttackMod',
          'attack',
          1,
          EditorUnit.percent,
        ),
        editorSlider('FilterEnvelopeAmpMod', 'amount', 2, EditorUnit.percent),
      ],
    ),
    analogLfoRow('lfo', 'LFO'),
    EditorRow(
      'lfoStart',
      const [],
      more: [
        editorSlider(
          'LFODelay',
          'delay',
          0,
          EditorUnit.seconds,
          knob: const EditorKnob(0.2, 5, offAtZero: true),
        ),
        editorSlider(
          'LFOFadeIn',
          'fadeIn',
          1,
          EditorUnit.seconds,
          knob: const EditorKnob(0.2, 5),
        ),
      ],
    ),
  ]),
  EditorTab('body', [
    EditorRow('body', [
      editorCheck('BodyToggle', 'enabled', 0),
      editorPicker(
        'BodyType',
        'type',
        1,
        options: namedOptions(const ['piano', 'guitar', 'violin', 'generic']),
      ),
      editorPicker(
        'BodySize',
        'size',
        2,
        options: (_) => const ['XS', 'S', 'M', 'L', 'XL'],
      ),
      editorSlider('BodyDecay', 'decay', 3, EditorUnit.percent),
      editorSlider('BodyMix', 'mix', 4, EditorUnit.percent),
    ]),
    EditorRow('cuts', [
      editorSlider('BodyLowCut', 'lowCut', 0, EditorUnit.percent),
      editorSlider('BodyHighCut', 'highCut', 1, EditorUnit.percent),
    ]),
  ]),
  EditorTab('voice', [
    EditorRow(
      'voices',
      [
        editorSlider('BodyLevel', 'volume', 0, EditorUnit.percent),
        editorPicker('Polyphony', 'voiceCount', 1, options: analogVoiceCounts),
      ],
      more: [
        editorSelector(
          'KeyboardPriority',
          'notePriority',
          2,
          namedOptions(const ['high', 'low', 'last']),
        ),
        editorSlider(
          'KeyboardStretch',
          'stretch',
          3,
          EditorUnit.percentFromMiddle,
        ),
        editorSlider('KeyboardError', 'tuningError', 4, EditorUnit.percent),
      ],
    ),
    _analogVoiceRows[0].withMore([
      editorSlider('KeyboardUnisonDelay', 'delay', 3, EditorUnit.percent),
    ]),
    _analogVoiceRows[1].withMore([
      editorCheck('PortamentoProportional', 'constantTime', 2),
      editorCheck('PortamentoLegato', 'legato', 3),
    ]),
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
        editorStepper(
          'PitchBendRange',
          'pitchBendRange',
          3,
          EditorUnit.semitones,
        ),
      ],
    ),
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
  ]),
]);
