import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/l10n/l10n.dart';

const _osc1Waves = [
  'sine',
  'triangle',
  'sharkTooth',
  'saturated',
  'saw',
  'pulse',
  'rectangle',
];
const _osc2Waves = ['sine', 'triangle', 'saturated', 'saw', 'rectangle'];
const _sources = [
  'env1',
  'env2Cyc',
  'lfo',
  'key',
  'velocity',
  'modwheel',
  'pressure',
  'slide',
];
const _targets = [
  'none',
  'osc1Gain',
  'osc1Shape',
  'osc2Gain',
  'osc2Detune',
  'noiseGain',
  'lpFrequency',
  'lpResonance',
  'hpFrequency',
  'lfoRate',
  'cycEnvRate',
  'mainVolume',
];

/// The rate modes, `RATE_FREQ`, `RATE_TIME`, `RATE_RATIO` and `RATE_SYNC`
/// in `drift_voice.c`: a rate in hertz, a period in seconds, a ratio to the
/// note's frequency, or a division of the tempo.
const _rateModes = ['frequency', 'timeMode', 'ratio', 'sync'];

/// The LFO shapes, `lfo_shape()` in `drift_voice.c` case by case: a sine; a
/// triangle; a ramp that rises; one that falls; a square; a new random
/// value each half cycle; random values joined by smooth slopes; and two
/// that fall from full to nothing once, straight and curved, then hold
/// (the engine restarts them on every note).
const _lfoShapes = [
  'sine',
  'triangle',
  'sawUp',
  'sawDown',
  'square',
  'randomSteps',
  'randomSmooth',
  'fallOnce',
  'fallOnceCurved',
];

/// The voice counts `Global_VoiceCount` 0..4 selects: `kVoiceLanes` in
/// `drift_voice.c`.
const List<int> _voiceCounts = [4, 8, 16, 24, 32];

/// The synced rates `*_SyncedRate` 0..21 select, as fractions of a bar of
/// 4/4: `kSyncDivision` in `drift_voice.c`, slowest first.
const List<(int, int)> _syncDivisions = [
  (8, 1),
  (6, 1),
  (4, 1),
  (3, 1),
  (2, 1),
  (3, 2),
  (1, 1),
  (3, 4),
  (1, 2),
  (3, 8),
  (1, 3),
  (5, 16),
  (1, 4),
  (3, 16),
  (1, 6),
  (1, 8),
  (1, 12),
  (1, 16),
  (1, 24),
  (1, 32),
  (1, 48),
  (1, 64),
];

/// The musical names of the synced rates: whole bars, a bar and a half,
/// a note value, a dotted one (three halves of it), a triplet (two thirds
/// of it), or a fraction that is none of these (5/16).
List<String> _syncedRateNames(AppLocalizations l10n) => [
  for (final (n, d) in _syncDivisions) _syncedRateName(l10n, n, d),
];

String _syncedRateName(AppLocalizations l10n, int n, int d) {
  if (d == 1) return l10n.deviceEditorSyncBars(n);
  if (n == 3 && d == 2) return l10n.deviceEditorSyncBarAndHalf;
  if (n == 1 && d % 3 == 0) {
    return l10n.deviceEditorSyncTriplet('1/${d * 2 ~/ 3}');
  }
  if (n == 1) return '1/$d';
  if (n == 3 && d.isEven) return l10n.deviceEditorSyncDotted('1/${d ~/ 2}');
  return '$n/$d';
}

/// A rate object's rate controls (the LFO's, the cycling envelope's) at
/// [column]: each shown only in its own rate mode.
List<EditorControl> _rates(String prefix, int column) {
  final mode = '${prefix}_Mode';
  return [
    editorSlider(
      '${prefix}_Rate',
      'rate',
      column,
      EditorUnit.hertz,
      scale: EditorScale.log,
      shownWhen: (name: mode, value: 0),
    ),
    editorSlider(
      '${prefix}_Time',
      'period',
      column,
      EditorUnit.seconds,
      scale: EditorScale.log,
      shownWhen: (name: mode, value: 1),
    ),
    editorSlider(
      '${prefix}_Ratio',
      'ratio',
      column,
      EditorUnit.ratio,
      scale: EditorScale.log,
      shownWhen: (name: mode, value: 2),
    ),
    editorPicker(
      '${prefix}_SyncedRate',
      'syncedRate',
      column,
      options: _syncedRateNames,
      shownWhen: (name: mode, value: 3),
    ),
  ];
}

List<EditorControl> _adsr(String envelope) => [
  editorSlider(
    '${envelope}_Attack',
    'attack',
    1,
    EditorUnit.seconds,
    scale: EditorScale.power,
    curve: 5,
  ),
  editorSlider(
    '${envelope}_Decay',
    'decay',
    2,
    EditorUnit.seconds,
    scale: EditorScale.power,
    curve: 5,
  ),
  editorSlider('${envelope}_Sustain', 'sustain', 3, EditorUnit.percent),
  editorSlider(
    '${envelope}_Release',
    'release',
    4,
    EditorUnit.seconds,
    scale: EditorScale.power,
    curve: 5,
  ),
];

/// Drift's editor (pen 54, `Drift editor`). Every tab together holds the 79
/// values a player can change; the serial number is kept as stored and not
/// shown.
final DeviceEditorLayout driftEditorLayout = DeviceEditorLayout([
  EditorTab('oscillators', [
    EditorRow('osc1', [
      editorPicker(
        'Oscillator1_Type',
        'wave',
        0,
        options: namedOptions(_osc1Waves),
      ),
      editorSlider('Oscillator1_Shape', 'shape', 1, EditorUnit.percent),
      editorSlider(
        'Oscillator1_ShapeMod',
        'shapeMod',
        2,
        EditorUnit.signedPercent,
      ),
      editorPicker(
        'Oscillator1_ShapeModSource',
        'shapeModSource',
        3,
        options: namedOptions(_sources),
      ),
      editorStepper('Oscillator1_Transpose', 'octave', 4, EditorUnit.count),
    ]),
    EditorRow('osc2', [
      editorPicker(
        'Oscillator2_Type',
        'wave',
        0,
        options: namedOptions(_osc2Waves),
      ),
      editorSlider('Oscillator2_Detune', 'detune', 1, EditorUnit.fineSemitones),
      editorStepper('Oscillator2_Transpose', 'octave', 2, EditorUnit.count),
    ]),
    EditorRow('pitchMod', [
      editorPicker(
        'PitchModulation_Source1',
        'source1',
        0,
        options: namedOptions(_sources),
      ),
      editorSlider(
        'PitchModulation_Amount1',
        'amount1',
        1,
        EditorUnit.signedPercent,
      ),
      editorPicker(
        'PitchModulation_Source2',
        'source2',
        2,
        options: namedOptions(_sources),
      ),
      editorSlider(
        'PitchModulation_Amount2',
        'amount2',
        3,
        EditorUnit.signedPercent,
      ),
    ]),
  ]),
  EditorTab('mixer', [
    for (final (row, on, level, through) in const [
      (
        'osc1',
        'Mixer_OscillatorOn1',
        'Mixer_OscillatorGain1',
        'Filter_OscillatorThrough1',
      ),
      (
        'osc2',
        'Mixer_OscillatorOn2',
        'Mixer_OscillatorGain2',
        'Filter_OscillatorThrough2',
      ),
      ('noise', 'Mixer_NoiseOn', 'Mixer_NoiseLevel', 'Filter_NoiseThrough'),
    ])
      EditorRow(row, [
        editorCheck(on, 'enabled', 0),
        editorSlider(level, 'level', 1, EditorUnit.decibels),
        editorCheck(through, 'intoFilter', 2),
      ]),
  ]),
  EditorTab('filter', [
    EditorRow('lowPass', [
      editorSelector(
        'Filter_Type',
        'type',
        0,
        namedOptions(const ['filterOne', 'filterTwo']),
      ),
      editorSlider(
        'Filter_Frequency',
        'frequency',
        1,
        EditorUnit.hertz,
        scale: EditorScale.log,
      ),
      editorSlider('Filter_Resonance', 'resonance', 2, EditorUnit.percent),
      editorSlider('Filter_Tracking', 'keyTracking', 3, EditorUnit.percent),
    ]),
    EditorRow('highPass', [
      editorSlider(
        'Filter_HiPassFrequency',
        'frequency',
        0,
        EditorUnit.hertz,
        scale: EditorScale.log,
      ),
    ]),
    EditorRow('modulation', [
      editorPicker(
        'Filter_ModSource1',
        'source1',
        0,
        options: namedOptions(_sources),
      ),
      editorSlider('Filter_ModAmount1', 'amount1', 1, EditorUnit.signedPercent),
      editorPicker(
        'Filter_ModSource2',
        'source2',
        2,
        options: namedOptions(_sources),
      ),
      editorSlider('Filter_ModAmount2', 'amount2', 3, EditorUnit.signedPercent),
    ]),
  ]),
  EditorTab('envelopes', [
    EditorRow('env1', _adsr('Envelope1')),
    EditorRow('env2', [
      editorSelector(
        'Global_Envelope2Mode',
        'mode',
        0,
        namedOptions(const ['envelope', 'cycling']),
      ),
      ..._adsr('Envelope2'),
    ]),
    EditorRow('cycling', [
      editorSelector(
        'CyclingEnvelope_Mode',
        'rateMode',
        0,
        namedOptions(_rateModes),
        span: 2,
      ),
      ..._rates('CyclingEnvelope', 2),
    ]),
    EditorRow('cycleShape', [
      editorSlider(
        'CyclingEnvelope_MidPoint',
        'midPoint',
        0,
        EditorUnit.percent,
      ),
      editorSlider('CyclingEnvelope_Hold', 'hold', 1, EditorUnit.percent),
    ]),
  ]),
  EditorTab('lfo', [
    EditorRow('lfo', [
      editorPicker('Lfo_Shape', 'shape', 0, options: namedOptions(_lfoShapes)),
      editorSlider('Lfo_Amount', 'amount', 1, EditorUnit.percent),
      editorCheck('Lfo_Retrigger', 'retrigger', 2),
    ]),
    EditorRow('rate', [
      editorSelector(
        'Lfo_Mode',
        'rateMode',
        0,
        namedOptions(_rateModes),
        span: 2,
      ),
      ..._rates('Lfo', 2),
    ]),
    EditorRow('modulation', [
      editorPicker(
        'Lfo_ModSource',
        'source',
        0,
        options: namedOptions(_sources),
      ),
      editorSlider('Lfo_ModAmount', 'amount', 1, EditorUnit.signedPercent),
    ]),
  ]),
  EditorTab('modMatrix', [
    for (final slot in const [1, 2, 3])
      EditorRow('slot$slot', [
        editorPicker(
          'ModulationMatrix_Source$slot',
          'source',
          0,
          options: namedOptions(_sources),
        ),
        editorPicker(
          'ModulationMatrix_Target$slot',
          'target',
          1,
          options: namedOptions(_targets),
        ),
        editorSlider(
          'ModulationMatrix_Amount$slot',
          'amount',
          2,
          EditorUnit.signedPercent,
        ),
      ]),
  ]),
  EditorTab('voice', [
    EditorRow('voices', [
      editorSelector(
        'Global_VoiceMode',
        'voiceMode',
        0,
        namedOptions(const ['poly', 'mono', 'stereo', 'unison']),
        span: 2,
      ),
      editorPicker(
        'Global_VoiceCount',
        'voiceCount',
        2,
        options: (_) => [for (final count in _voiceCounts) '$count'],
      ),
      editorSlider(
        'Global_Glide',
        'glide',
        3,
        EditorUnit.seconds,
        scale: EditorScale.power,
        curve: 4,
      ),
      editorCheck('Global_Legato', 'legato', 4),
    ]),
    EditorRow('depth', [
      editorSlider('Global_MonoVoiceDepth', 'monoDepth', 0, EditorUnit.percent),
      editorSlider(
        'Global_StereoVoiceDepth',
        'stereoDepth',
        1,
        EditorUnit.percent,
      ),
      editorSlider(
        'Global_UnisonVoiceDepth',
        'unisonDepth',
        2,
        EditorUnit.percent,
      ),
      editorSlider('Global_DriftDepth', 'drift', 3, EditorUnit.percent),
    ]),
    EditorRow('pitchLevel', [
      editorStepper('Global_Transpose', 'transpose', 0, EditorUnit.semitones),
      editorStepper(
        'Global_PitchBendRange',
        'pitchBendRange',
        1,
        EditorUnit.semitones,
      ),
      editorSlider('Global_Volume', 'volume', 2, EditorUnit.percent),
      editorSlider(
        'Global_VolVelMod',
        'velocityToVolume',
        3,
        EditorUnit.percent,
      ),
    ]),
    EditorRow('engine', [
      editorCheck('Global_ResetOscillatorPhase', 'resetPhase', 0),
      editorCheck('Global_HiQuality', 'highQuality', 1),
    ]),
  ]),
]);
