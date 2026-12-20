import 'package:segno/instruments/view/device_editor_layout.dart';

/// The keys that play Impulse's eight slots, C3 to C4 on the white keys.
const List<int> impulseSlotKeys = [60, 62, 64, 65, 67, 69, 71, 72];

/// Slot [slot]'s rows: where its sample starts and how it is pitched and
/// stretched, its filter, saturator and decay, then its level and pan.
List<EditorRow> _slotRows(int slot) {
  String p(String name) => '$name.$slot';
  return [
    EditorRow('playback', [
      editorSlider(p('StartStart'), 'start', 0, EditorUnit.milliseconds),
      editorCheck(p('StartSoft'), 'softStart', 1),
      editorCheck(p('VolumeSolo'), 'solo', 2),
      editorCheck(p('VolumeMute'), 'mute', 3),
    ]),
    EditorRow('pitch', [
      editorSlider(
        p('StartTune'),
        'transpose',
        0,
        EditorUnit.fineSemitones,
        fromMiddle: true,
      ),
      editorSlider(p('StartVelocity'), 'velocity', 1, EditorUnit.percent),
      editorSlider(p('StartRandom'), 'random', 2, EditorUnit.percent),
    ]),
    EditorRow('stretch', [
      editorSelector(
        p('StartStretchType'),
        'mode',
        0,
        namedOptions(const ['modeA', 'modeB']),
      ),
      editorSlider(
        p('StartStretch'),
        'stretch',
        1,
        EditorUnit.signedPercent,
        fromMiddle: true,
      ),
      editorSlider(
        p('StartStretchVel'),
        'velocity',
        2,
        EditorUnit.signedPercent,
        fromMiddle: true,
      ),
    ]),
    EditorRow('filter', [
      editorCheck(p('FilterOn'), 'enabled', 0),
      editorPicker(
        p('FilterType'),
        'type',
        1,
        options: namedOptions(const [
          'lp12',
          'lp24',
          'bp6',
          'bp12',
          'hp12',
          'hp24',
          'notch',
        ]),
      ),
      editorSlider(
        p('FilterFreq'),
        'frequency',
        2,
        EditorUnit.hertz,
        scale: EditorScale.log,
      ),
      editorSlider(p('FilterQ'), 'resonance', 3, EditorUnit.amount),
    ]),
    EditorRow('modulation', [
      editorSlider(
        p('FilterVelocity'),
        'frequencyByVelocity',
        0,
        EditorUnit.percent,
      ),
      editorSlider(p('FilterRandom'), 'random', 1, EditorUnit.percent),
    ]),
    EditorRow('saturator', [
      editorCheck(p('DecaySatOn'), 'enabled', 0),
      editorSlider(p('DecayDrive'), 'drive', 1, EditorUnit.decibelValue),
    ]),
    EditorRow('envelope', [
      editorSelector(
        p('DecayDecayType'),
        'mode',
        0,
        namedOptions(const ['trigger', 'gate']),
      ),
      editorSlider(
        p('DecayDecay'),
        'decay',
        1,
        EditorUnit.milliseconds,
        scale: EditorScale.log,
      ),
    ]),
    EditorRow('output', [
      editorSlider(
        p('VolumeVolume'),
        'volume',
        0,
        EditorUnit.decibelValue,
        fromMiddle: true,
      ),
      editorSlider(p('VolumeVolumeVel'), 'velocity', 1, EditorUnit.percent),
      editorSlider(
        p('VolumePan'),
        'pan',
        2,
        EditorUnit.signedPercent,
        fromMiddle: true,
      ),
      editorSlider(p('VolumePanVel'), 'panByVelocity', 3, EditorUnit.percent),
      editorSlider(p('VolumePanRand'), 'randomPan', 4, EditorUnit.percent),
    ]),
  ];
}

/// Impulse's editor: its eight sample slots, one shown at a time under a
/// button for each, as Live shows one slot's controls under the row of
/// slots; then the settings of the whole device. A slot's settings fill
/// eight rows, so eight slots side by side would not fit, and a tab for
/// each would leave no room for the device's own.
final impulseEditorLayout = DeviceEditorLayout([
  EditorTab.slots(EditorSlots(keys: impulseSlotKeys, rowsOf: _slotRows)),
  EditorTab('global', [
    EditorRow('global', [
      editorSlider(
        'GlobalVolume',
        'volume',
        0,
        EditorUnit.decibelValue,
        fromMiddle: true,
      ),
      editorSlider(
        'GlobalPitch',
        'transpose',
        1,
        EditorUnit.fineSemitones,
        fromMiddle: true,
      ),
      editorSlider(
        'GlobalTime',
        'timeScale',
        2,
        EditorUnit.signedPercent,
        fromMiddle: true,
      ),
      editorCheck('LinkVoices7and8', 'link78', 3),
    ]),
  ]),
]);
