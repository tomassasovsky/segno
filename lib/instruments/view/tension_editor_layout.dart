import 'package:segno/instruments/view/analog_editor_layout.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';

/// Tension's editor: its main settings. The filter, the LFO, unison and
/// glide are Analog's.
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
    EditorRow('contact', [
      editorSlider('GeoExcitatorPosition', 'position', 0, EditorUnit.percent),
      editorSlider('ExcitatorDamping', 'damping', 1, EditorUnit.percent),
    ]),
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
    EditorRow('damper', [
      editorCheck('DamperToggle', 'enabled', 0),
      editorSlider('DamperMass', 'mass', 1, EditorUnit.percent),
      editorSlider('DamperStiffness', 'stiffness', 2, EditorUnit.percent),
      editorSlider('DamperVelocity', 'speed', 3, EditorUnit.percent),
      editorSlider('GeoDamperPosition', 'position', 4, EditorUnit.percent),
    ]),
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
    EditorRow('modulation', [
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
    ]),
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
    analogLfoRow('lfo', 'LFO'),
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
    EditorRow('voices', [
      editorSlider('BodyLevel', 'volume', 0, EditorUnit.percent),
      editorPicker('Polyphony', 'voiceCount', 1, options: analogVoiceCounts),
    ]),
    ...analogVoiceRows(),
    EditorRow('pitch', [
      editorStepper('Octave', 'octave', 0, EditorUnit.count),
      editorStepper('Transpose', 'transpose', 1, EditorUnit.semitones),
      editorSlider('KeyboardFineTune', 'detune', 2, EditorUnit.centsFromMiddle),
    ]),
  ]),
]);
