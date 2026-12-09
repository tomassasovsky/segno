import 'dart:math' as math;

import 'package:segno/l10n/l10n.dart';

/// The Drift editor's tabs, one per group of Drift's controls (pen 54,
/// `Drift editor`).
enum DriftTab {
  /// Both oscillators and their pitch modulation.
  oscillators,

  /// Each source's switch, level and filter routing.
  mixer,

  /// The low-pass and high-pass filters and their modulation.
  filter,

  /// Envelopes 1 and 2 and the cycling envelope.
  envelopes,

  /// The LFO.
  lfo,

  /// The three modulation slots.
  modMatrix,

  /// Voices, depth, pitch, level and the engine switches.
  voice,
}

/// How a control shows its parameter.
enum DriftControlKind {
  /// The panel slider, its readout in the label row.
  slider,

  /// A button naming the option, opening the list of options (more than
  /// four).
  picker,

  /// The segmented selector (four options or fewer).
  selector,

  /// The check square with On or Off.
  check,

  /// Minus and plus, the whole number between them.
  stepper,
}

/// How a control's value reads.
enum DriftUnit {
  /// 0..1 as a percentage.
  percent,

  /// -1..1 as a signed percentage.
  signedPercent,

  /// Hertz, kilohertz from 1 kHz.
  hertz,

  /// Seconds, milliseconds under one second.
  seconds,

  /// A linear gain in decibels.
  decibels,

  /// A ratio to the note's frequency.
  ratio,

  /// Semitones to two places, signed.
  fineSemitones,

  /// Whole semitones.
  semitones,

  /// A plain whole number (octaves).
  count,

  /// An option's name.
  option,
}

/// How a slider's position maps onto its range.
enum DriftScale {
  /// Even steps.
  linear,

  /// Even ratios (frequencies, rates, ratios).
  log,

  /// A power curve for times that start at zero: fine near the bottom.
  power,
}

/// One control: the parameter it edits (its name in the preset), its label
/// key ([AppLocalizations.driftControl]), how it shows, and where it sits.
class DriftControl {
  /// Creates a [DriftControl].
  const new(
    this.parameter,
    this.label, {
    required this.kind,
    required this.column,
    this.unit = DriftUnit.option,
    this.scale = DriftScale.linear,
    this.curve = 1,
    this.span = 1,
    this.options = const [],
    this.shownWhen,
  });

  /// The parameter's name in the preset.
  final String parameter;

  /// The label key.
  final String label;

  /// How it shows.
  final DriftControlKind kind;

  /// Its first column, 0..4.
  final int column;

  /// How many columns it spans.
  final int span;

  /// How its value reads.
  final DriftUnit unit;

  /// How a slider maps its position.
  final DriftScale scale;

  /// A [DriftScale.power] slider's exponent.
  final double curve;

  /// A picker's or selector's option keys ([AppLocalizations.driftOption])
  /// by stored index; empty for the synced rates ([syncedRateName]) and
  /// the voice counts ([voiceCounts]), which name their own.
  final List<String> options;

  /// The rate mode it belongs to: shown only while parameter `name` holds
  /// `value`.
  final ({String name, int value})? shownWhen;
}

/// One row of a tab: its name key ([AppLocalizations.driftRow]) and its
/// controls.
class DriftRow {
  /// Creates a [DriftRow].
  const new(this.label, this.controls);

  /// The name key.
  final String label;

  /// Its controls.
  final List<DriftControl> controls;
}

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
const List<int> voiceCounts = [4, 8, 16, 24, 32];

/// The synced rates `*_SyncedRate` 0..21 select, as fractions of a bar of
/// 4/4: `kSyncDivision` in `drift_voice.c`, slowest first.
const List<(int, int)> syncDivisions = [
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

/// The musical name of synced rate [index]: whole bars, a bar and a half,
/// a note value, a dotted one (three halves of it), a triplet (two thirds
/// of it), or a fraction that is none of these (5/16).
String syncedRateName(AppLocalizations l10n, int index) {
  final (n, d) = syncDivisions[index.clamp(0, syncDivisions.length - 1)];
  if (d == 1) return l10n.driftSyncBars(n);
  if (n == 3 && d == 2) return l10n.driftSyncBarAndHalf;
  if (n == 1 && d % 3 == 0) return l10n.driftSyncTriplet('1/${d * 2 ~/ 3}');
  if (n == 1) return '1/$d';
  if (n == 3 && d.isEven) return l10n.driftSyncDotted('1/${d ~/ 2}');
  return '$n/$d';
}

/// The name of [control]'s option [index].
String driftOptionName(
  AppLocalizations l10n,
  DriftControl control,
  int index,
) => switch (control.parameter) {
  'Lfo_SyncedRate' ||
  'CyclingEnvelope_SyncedRate' => syncedRateName(l10n, index),
  'Global_VoiceCount' => '${voiceCounts[index.clamp(0, 4)]}',
  _ => l10n.driftOption(
    control.options[index.clamp(0, control.options.length - 1)],
  ),
};

/// How many options [control] offers.
int driftOptionCount(DriftControl control) => switch (control.parameter) {
  'Lfo_SyncedRate' || 'CyclingEnvelope_SyncedRate' => syncDivisions.length,
  'Global_VoiceCount' => voiceCounts.length,
  _ => control.options.length,
};

DriftControl _slider(
  String parameter,
  String label,
  int column,
  DriftUnit unit, {
  DriftScale scale = DriftScale.linear,
  double curve = 1,
  ({String name, int value})? shownWhen,
}) => DriftControl(
  parameter,
  label,
  kind: DriftControlKind.slider,
  column: column,
  unit: unit,
  scale: scale,
  curve: curve,
  shownWhen: shownWhen,
);

DriftControl _picker(
  String parameter,
  String label,
  int column, {
  List<String> options = const [],
  ({String name, int value})? shownWhen,
}) => DriftControl(
  parameter,
  label,
  kind: DriftControlKind.picker,
  column: column,
  options: options,
  shownWhen: shownWhen,
);

DriftControl _selector(
  String parameter,
  String label,
  int column,
  List<String> options, {
  int span = 1,
}) => DriftControl(
  parameter,
  label,
  kind: DriftControlKind.selector,
  column: column,
  options: options,
  span: span,
);

DriftControl _check(String parameter, String label, int column) => DriftControl(
  parameter,
  label,
  kind: DriftControlKind.check,
  column: column,
);

DriftControl _stepper(
  String parameter,
  String label,
  int column,
  DriftUnit unit,
) => DriftControl(
  parameter,
  label,
  kind: DriftControlKind.stepper,
  column: column,
  unit: unit,
);

/// A rate object's rate controls (the LFO's, the cycling envelope's) at
/// [column]: each shown only in its own rate mode.
List<DriftControl> _rates(String prefix, int column) {
  final mode = '${prefix}_Mode';
  return [
    _slider(
      '${prefix}_Rate',
      'rate',
      column,
      DriftUnit.hertz,
      scale: DriftScale.log,
      shownWhen: (name: mode, value: 0),
    ),
    _slider(
      '${prefix}_Time',
      'period',
      column,
      DriftUnit.seconds,
      scale: DriftScale.log,
      shownWhen: (name: mode, value: 1),
    ),
    _slider(
      '${prefix}_Ratio',
      'ratio',
      column,
      DriftUnit.ratio,
      scale: DriftScale.log,
      shownWhen: (name: mode, value: 2),
    ),
    _picker(
      '${prefix}_SyncedRate',
      'syncedRate',
      column,
      shownWhen: (name: mode, value: 3),
    ),
  ];
}

List<DriftControl> _adsr(String envelope) => [
  _slider(
    '${envelope}_Attack',
    'attack',
    1,
    DriftUnit.seconds,
    scale: DriftScale.power,
    curve: 5,
  ),
  _slider(
    '${envelope}_Decay',
    'decay',
    2,
    DriftUnit.seconds,
    scale: DriftScale.power,
    curve: 5,
  ),
  _slider('${envelope}_Sustain', 'sustain', 3, DriftUnit.percent),
  _slider(
    '${envelope}_Release',
    'release',
    4,
    DriftUnit.seconds,
    scale: DriftScale.power,
    curve: 5,
  ),
];

/// The rows of [tab]. Every tab together holds the 79 values a player can
/// change; the serial number is kept as stored and not shown.
List<DriftRow> driftRows(DriftTab tab) => switch (tab) {
  DriftTab.oscillators => [
    DriftRow('osc1', [
      _picker('Oscillator1_Type', 'wave', 0, options: _osc1Waves),
      _slider('Oscillator1_Shape', 'shape', 1, DriftUnit.percent),
      _slider('Oscillator1_ShapeMod', 'shapeMod', 2, DriftUnit.signedPercent),
      _picker(
        'Oscillator1_ShapeModSource',
        'shapeModSource',
        3,
        options: _sources,
      ),
      _stepper('Oscillator1_Transpose', 'octave', 4, DriftUnit.count),
    ]),
    DriftRow('osc2', [
      _picker('Oscillator2_Type', 'wave', 0, options: _osc2Waves),
      _slider('Oscillator2_Detune', 'detune', 1, DriftUnit.fineSemitones),
      _stepper('Oscillator2_Transpose', 'octave', 2, DriftUnit.count),
    ]),
    DriftRow('pitchMod', [
      _picker('PitchModulation_Source1', 'source1', 0, options: _sources),
      _slider('PitchModulation_Amount1', 'amount1', 1, DriftUnit.signedPercent),
      _picker('PitchModulation_Source2', 'source2', 2, options: _sources),
      _slider('PitchModulation_Amount2', 'amount2', 3, DriftUnit.signedPercent),
    ]),
  ],
  DriftTab.mixer => [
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
      DriftRow(row, [
        _check(on, 'enabled', 0),
        _slider(level, 'level', 1, DriftUnit.decibels),
        _check(through, 'intoFilter', 2),
      ]),
  ],
  DriftTab.filter => [
    DriftRow('lowPass', [
      _selector('Filter_Type', 'type', 0, const ['filterOne', 'filterTwo']),
      _slider(
        'Filter_Frequency',
        'frequency',
        1,
        DriftUnit.hertz,
        scale: DriftScale.log,
      ),
      _slider('Filter_Resonance', 'resonance', 2, DriftUnit.percent),
      _slider('Filter_Tracking', 'keyTracking', 3, DriftUnit.percent),
    ]),
    DriftRow('highPass', [
      _slider(
        'Filter_HiPassFrequency',
        'frequency',
        0,
        DriftUnit.hertz,
        scale: DriftScale.log,
      ),
    ]),
    DriftRow('modulation', [
      _picker('Filter_ModSource1', 'source1', 0, options: _sources),
      _slider('Filter_ModAmount1', 'amount1', 1, DriftUnit.signedPercent),
      _picker('Filter_ModSource2', 'source2', 2, options: _sources),
      _slider('Filter_ModAmount2', 'amount2', 3, DriftUnit.signedPercent),
    ]),
  ],
  DriftTab.envelopes => [
    DriftRow('env1', _adsr('Envelope1')),
    DriftRow('env2', [
      _selector('Global_Envelope2Mode', 'mode', 0, const [
        'envelope',
        'cycling',
      ]),
      ..._adsr('Envelope2'),
    ]),
    DriftRow('cycling', [
      _selector('CyclingEnvelope_Mode', 'rateMode', 0, _rateModes, span: 2),
      ..._rates('CyclingEnvelope', 2),
    ]),
    DriftRow('cycleShape', [
      _slider('CyclingEnvelope_MidPoint', 'midPoint', 0, DriftUnit.percent),
      _slider('CyclingEnvelope_Hold', 'hold', 1, DriftUnit.percent),
    ]),
  ],
  DriftTab.lfo => [
    DriftRow('lfo', [
      _picker('Lfo_Shape', 'shape', 0, options: _lfoShapes),
      _slider('Lfo_Amount', 'amount', 1, DriftUnit.percent),
      _check('Lfo_Retrigger', 'retrigger', 2),
    ]),
    DriftRow('rate', [
      _selector('Lfo_Mode', 'rateMode', 0, _rateModes, span: 2),
      ..._rates('Lfo', 2),
    ]),
    DriftRow('modulation', [
      _picker('Lfo_ModSource', 'source', 0, options: _sources),
      _slider('Lfo_ModAmount', 'amount', 1, DriftUnit.signedPercent),
    ]),
  ],
  DriftTab.modMatrix => [
    for (final slot in const [1, 2, 3])
      DriftRow('slot$slot', [
        _picker('ModulationMatrix_Source$slot', 'source', 0, options: _sources),
        _picker('ModulationMatrix_Target$slot', 'target', 1, options: _targets),
        _slider(
          'ModulationMatrix_Amount$slot',
          'amount',
          2,
          DriftUnit.signedPercent,
        ),
      ]),
  ],
  DriftTab.voice => [
    DriftRow('voices', [
      _selector('Global_VoiceMode', 'voiceMode', 0, const [
        'poly',
        'mono',
        'stereo',
        'unison',
      ], span: 2),
      _picker('Global_VoiceCount', 'voiceCount', 2),
      _slider(
        'Global_Glide',
        'glide',
        3,
        DriftUnit.seconds,
        scale: DriftScale.power,
        curve: 4,
      ),
      _check('Global_Legato', 'legato', 4),
    ]),
    DriftRow('depth', [
      _slider('Global_MonoVoiceDepth', 'monoDepth', 0, DriftUnit.percent),
      _slider('Global_StereoVoiceDepth', 'stereoDepth', 1, DriftUnit.percent),
      _slider('Global_UnisonVoiceDepth', 'unisonDepth', 2, DriftUnit.percent),
      _slider('Global_DriftDepth', 'drift', 3, DriftUnit.percent),
    ]),
    DriftRow('pitchLevel', [
      _stepper('Global_Transpose', 'transpose', 0, DriftUnit.semitones),
      _stepper(
        'Global_PitchBendRange',
        'pitchBendRange',
        1,
        DriftUnit.semitones,
      ),
      _slider('Global_Volume', 'volume', 2, DriftUnit.percent),
      _slider('Global_VolVelMod', 'velocityToVolume', 3, DriftUnit.percent),
    ]),
    DriftRow('engine', [
      _check('Global_ResetOscillatorPhase', 'resetPhase', 0),
      _check('Global_HiQuality', 'highQuality', 1),
    ]),
  ],
};

/// Whether [control] shows while the sound holds [values]: a rate control
/// only in its own rate mode.
bool driftShows(DriftControl control, Map<String, double> values) {
  final when = control.shownWhen;
  return when == null || (values[when.name] ?? 0).round() == when.value;
}

/// Whether setting [mode] (a rate mode) to [value] hides the control of
/// [parameter].
bool driftHides(DriftControl mode, int value, String parameter) {
  final shown = _controls[parameter]?.shownWhen;
  return shown != null && shown.name == mode.parameter && shown.value != value;
}

final Map<String, DriftControl> _controls = {
  for (final tab in DriftTab.values)
    for (final row in driftRows(tab))
      for (final c in row.controls) c.parameter: c,
};

/// [value] of a parameter over [min]..[max] as [control]'s slider
/// position, 0..1.
double driftPosition(
  DriftControl control,
  double value, {
  required double min,
  required double max,
}) {
  final v = value.clamp(min, max);
  final t = switch (control.scale) {
    DriftScale.linear => (v - min) / (max - min),
    DriftScale.log => math.log(v / min) / math.log(max / min),
    DriftScale.power => math.pow((v - min) / (max - min), 1 / control.curve),
  };
  return t.toDouble().clamp(0, 1);
}

/// [control]'s value at slider [position], 0..1, over [min]..[max].
double driftValueAt(
  DriftControl control,
  double position, {
  required double min,
  required double max,
}) {
  final t = position.clamp(0.0, 1.0);
  return switch (control.scale) {
    DriftScale.linear => min + (max - min) * t,
    DriftScale.log => min * math.pow(max / min, t),
    DriftScale.power => min + (max - min) * math.pow(t, control.curve),
  };
}

/// [value] as [unit] reads, in the engine's units.
String driftReadout(DriftUnit unit, double value) => switch (unit) {
  DriftUnit.percent => '${(value * 100).round()}%',
  DriftUnit.signedPercent => _signed((value * 100).round(), '%'),
  DriftUnit.hertz =>
    value >= 1000
        ? '${(value / 1000).toStringAsFixed(2)} kHz'
        : value >= 10
        ? '${value.round()} Hz'
        : '${value.toStringAsFixed(2)} Hz',
  DriftUnit.seconds =>
    value < 1
        ? '${(value * 1000).round()} ms'
        : '${value.toStringAsFixed(2)} s',
  DriftUnit.decibels => _decibels(value),
  DriftUnit.ratio => '×${value.toStringAsFixed(2)}',
  DriftUnit.fineSemitones =>
    value.abs() < 0.005
        ? '0.00 st'
        : '${value > 0 ? '+' : '-'}${value.abs().toStringAsFixed(2)} st',
  DriftUnit.semitones => '${value.round()} st',
  DriftUnit.count || DriftUnit.option => '${value.round()}',
};

String _signed(int value, String unit) =>
    value > 0 ? '+$value$unit' : '$value$unit';

String _decibels(double gain) {
  if (gain <= 0) return '-∞ dB';
  final db = 20 * math.log(gain) / math.ln10;
  final text = db.abs().toStringAsFixed(1);
  if (text == '0.0') return '0.0 dB';
  return '${db > 0 ? '+' : '-'}$text dB';
}
