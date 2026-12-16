import 'package:segno/instruments/view/device_editor_layout.dart';

/// Electric's editor: every setting the device plays. The range of an MPE
/// note's own bend is kept as stored and not shown.
final DeviceEditorLayout electricEditorLayout = DeviceEditorLayout([
  EditorTab('mallet', [
    EditorRow('stiffness', [
      editorSlider('MalletStiffness', 'amount', 0, EditorUnit.percent),
      editorSlider(
        'MalletStiffnessKeyboard',
        'keyboard',
        1,
        EditorUnit.percent,
      ),
      editorSlider(
        'MalletStiffnessVelocity',
        'velocity',
        2,
        EditorUnit.percent,
      ),
    ]),
    EditorRow('force', [
      editorSlider('MalletForceStrength', 'amount', 0, EditorUnit.percent),
      editorSlider('MalletForceKeyboard', 'keyboard', 1, EditorUnit.percent),
      editorSlider('MalletForceVelocity', 'velocity', 2, EditorUnit.percent),
    ]),
    EditorRow('noise', [
      editorSlider('MalletNoiseAmount', 'level', 0, EditorUnit.percent),
      editorSlider('MalletNoisePitch', 'pitch', 1, EditorUnit.percent),
      editorSlider('MalletNoiseDecay', 'decay', 2, EditorUnit.percent),
      editorSlider(
        'MalletNoiseKeyboardScaling',
        'keyboard',
        3,
        EditorUnit.percent,
      ),
    ]),
  ]),
  EditorTab('fork', [
    EditorRow('tine', [
      editorSlider('ForkTineVolume', 'level', 0, EditorUnit.percent),
      editorSlider('ForkTineDecay', 'decay', 1, EditorUnit.percent),
      editorSlider('ForkTineColor', 'color', 2, EditorUnit.percent),
      editorSlider(
        'ForkTineKeyboardScaling',
        'keyboard',
        3,
        EditorUnit.percent,
      ),
    ]),
    EditorRow('tone', [
      editorSlider('ForkToneBarVolume', 'level', 0, EditorUnit.percent),
      editorSlider('ForkToneBarDecay', 'decay', 1, EditorUnit.percent),
    ]),
    EditorRow('release', [
      editorSlider('ForkReleaseTime', 'period', 0, EditorUnit.percent),
    ]),
  ]),
  EditorTab('damperPickup', [
    EditorRow('damper', [
      editorSlider('DamperAmount', 'amount', 0, EditorUnit.percent),
      editorSlider('DamperTone', 'tone', 1, EditorUnit.percent),
      editorSlider('DamperBalance', 'pressRelease', 2, EditorUnit.percent),
    ]),
    EditorRow('pickup', [
      editorSelector(
        'PickupModel',
        'type',
        0,
        namedOptions(const ['electromagnetic', 'electrostatic']),
        span: 2,
      ),
      editorSlider('PickupSymmetry', 'symmetry', 2, EditorUnit.percent),
      editorSlider('PickupDistance', 'distance', 3, EditorUnit.percent),
    ]),
    EditorRow('pickupLevel', [
      editorSlider('PickupAmpIn', 'input', 0, EditorUnit.percent),
      editorSlider('PickupAmpOut', 'output', 1, EditorUnit.percent),
      editorSlider(
        'PickupAmpKeyboardScaling',
        'keyboard',
        2,
        EditorUnit.percentFromMiddle,
      ),
    ]),
  ]),
  EditorTab('voice', [
    EditorRow('voices', [
      editorSlider('Volume', 'volume', 0, EditorUnit.percent),
      editorPicker(
        'Polyphony',
        'voiceCount',
        1,
        options: (_) => [for (var count = 2; count <= 32; count++) '$count'],
      ),
    ]),
    EditorRow('pitch', [
      editorStepper(
        'KeyboardTranspose',
        'transpose',
        0,
        EditorUnit.semitonesFrom12,
      ),
      editorSlider('KeyboardFineTune', 'detune', 1, EditorUnit.centsFromMiddle),
      editorSlider(
        'KeyboardStretch',
        'stretch',
        2,
        EditorUnit.percentFromMiddle,
      ),
      editorSlider(
        'PitchBendRange',
        'pitchBendRange',
        3,
        EditorUnit.octavesInSemitones,
      ),
    ]),
  ]),
]);
