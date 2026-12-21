import 'dart:math' as math;

import 'package:segno/common/note_name.dart';
import 'package:segno/l10n/l10n.dart';

/// How a control shows its parameter.
enum EditorControlKind {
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
enum EditorUnit {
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

  /// Whole semitones stored 0..24, 12 in tune.
  semitonesFrom12,

  /// Octaves, read in semitones.
  octavesInSemitones,

  /// 0..1 as half a semitone down to half a semitone up, in cents.
  centsFromMiddle,

  /// 0..1 as -100% to +100%.
  percentFromMiddle,

  /// Analog's key tracking: 0..1 as the share of the keys' pitch the
  /// oscillator follows, 100% in the middle (`k1` in `analog_voice.c`).
  squaredTracking,

  /// Analog's oscillator detune: 0..1 as 3 semitones down to 3 up, the
  /// square of the distance from the middle (`det` in `analog_voice.c`).
  squaredDetune,

  /// Cents, signed.
  cents,

  /// Milliseconds, read as [seconds].
  milliseconds,

  /// A level already in decibels.
  decibelValue,

  /// 0..100 as a percentage.
  percentPoints,

  /// -100..100 as a signed percentage.
  signedPercentPoints,

  /// A whole ratio to the note's frequency, where 0 is half, -1 a quarter
  /// and -2 an eighth.
  harmonic,

  /// A plain whole number (octaves).
  count,

  /// A signed amount to two places, with no unit.
  amount,

  /// Degrees of a cycle.
  degrees,

  /// A MIDI note by its name, 60 as C3 (Live's naming).
  noteName,

  /// An option's name.
  option,
}

/// How a slider's position maps onto its range.
enum EditorScale {
  /// Even steps.
  linear,

  /// Even ratios (frequencies, rates, ratios).
  log,

  /// A power curve for times that start at zero: fine near the bottom.
  power,
}

/// What a 0..1 knob sets: from [low] to [high], every step an even ratio,
/// or an even amount when [linear].
class EditorKnob {
  /// Creates an [EditorKnob].
  const new(this.low, this.high, {this.linear = false, this.offAtZero = false});

  /// The value at 0.
  final double low;

  /// The value at 1.
  final double high;

  /// Whether the steps are even amounts, not even ratios.
  final bool linear;

  /// Whether the knob at 0 sets 0, not [low].
  final bool offAtZero;

  /// The value at [position], through the 127 steps the engine's `knob_m`
  /// divides a knob into.
  double at(double position) {
    if (offAtZero && position <= 0) return 0;
    final step = position <= 0.5 ? 128 * position : 126 * position + 1;
    return linear
        ? low + (high - low) * step / 127
        : low * math.pow(high / low, step / 127);
  }
}

/// When a control shows: while parameter `name` holds one of `values`.
typedef EditorShownWhen = ({String name, Set<int> values});

/// The names of a control's options, in the order they are stored.
typedef EditorOptions = List<String> Function(AppLocalizations l10n);

List<String> _noOptions(AppLocalizations _) => const [];

/// Options named by their keys ([AppLocalizations.deviceEditorOption]).
EditorOptions namedOptions(List<String> keys) =>
    (l10n) => [for (final key in keys) l10n.deviceEditorOption(key)];

/// One control: the parameter it edits (its name in the preset), its label
/// key ([AppLocalizations.deviceEditorControl]), how it shows, and where it
/// sits.
class EditorControl {
  /// Creates an [EditorControl].
  const new(
    this.parameter,
    this.label, {
    required this.kind,
    required this.column,
    this.unit = EditorUnit.option,
    this.scale = EditorScale.linear,
    this.curve = 1,
    this.knob,
    this.span = 1,
    this.options = _noOptions,
    this.shownWhen,
    this.fromMiddle = false,
  });

  /// Whether a slider fills from its middle, where the value is zero.
  final bool fromMiddle;

  /// The parameter's name in the preset.
  final String parameter;

  /// The label key.
  final String label;

  /// How it shows.
  final EditorControlKind kind;

  /// Its first column, 0..4.
  final int column;

  /// How many columns it spans.
  final int span;

  /// How its value reads.
  final EditorUnit unit;

  /// How a slider maps its position.
  final EditorScale scale;

  /// A [EditorScale.power] slider's exponent.
  final double curve;

  /// What a 0..1 knob sets, read in [unit]; null when the value is stored
  /// in [unit] already.
  final EditorKnob? knob;

  /// A picker's or selector's option names by stored index.
  final EditorOptions options;

  /// The mode it belongs to; null to show always.
  final EditorShownWhen? shownWhen;

  /// [value] of the parameter as the control reads.
  String readout(double value) => editorReadout(unit, knob?.at(value) ?? value);

  /// This control, shown only while [when] holds, unless it already
  /// belongs to a mode.
  EditorControl shownIn(EditorShownWhen when) => EditorControl(
    parameter,
    label,
    kind: kind,
    column: column,
    unit: unit,
    scale: scale,
    curve: curve,
    knob: knob,
    span: span,
    options: options,
    shownWhen: shownWhen ?? when,
    fromMiddle: fromMiddle,
  );
}

/// One row of a tab: its name key ([AppLocalizations.deviceEditorRow]) and its
/// controls.
class EditorRow {
  /// Creates an [EditorRow].
  const new(this.label, this.controls, {this.more = const []});

  /// The name key.
  final String label;

  /// Its main controls. A row without any shows only with More settings on.
  final List<EditorControl> controls;

  /// The controls More settings adds to it.
  final List<EditorControl> more;

  /// Its controls while More settings is on ([all]) or off.
  List<EditorControl> shown({required bool all}) => [
    ...controls,
    if (all) ...more,
  ];
}

/// What a tab's panel shows.
enum EditorTabPanel {
  /// The tab's rows.
  rows,

  /// A modulation matrix ([EditorTab.matrix]): the rows of one source, or
  /// every amount in use.
  modulation,

  /// Operator's drawn wave: its harmonics as bars, over the row of the
  /// oscillator shown.
  drawnWave,

  /// A device's sample slots ([EditorTab.slots]): a button for each slot,
  /// and the rows of the one picked.
  slots,
}

/// One tab: its name key ([AppLocalizations.deviceEditorTab]) and its rows.
class EditorTab {
  /// Creates an [EditorTab].
  const new(
    this.name,
    this.rows, {
    this.panel = EditorTabPanel.rows,
    this.bars = const [],
    this.matrix,
  }) : slots = null;

  /// A modulation tab's matrix.
  const new modulation(EditorMatrix this.matrix)
    : name = 'modulation',
      rows = const [],
      panel = EditorTabPanel.modulation,
      bars = const [],
      slots = null;

  /// A tab of sample slots, one shown at a time.
  const new slots(EditorSlots this.slots)
    : name = 'slots',
      rows = const [],
      panel = EditorTabPanel.slots,
      bars = const [],
      matrix = null;

  /// The matrix a modulation tab shows; null for another tab.
  final EditorMatrix? matrix;

  /// The slots a slots tab shows; null for another tab.
  final EditorSlots? slots;

  /// The name key.
  final String name;

  /// What its panel shows.
  final EditorTabPanel panel;

  /// The controls it draws as bars, not in [rows].
  final List<EditorControl> bars;

  /// Its rows, top to bottom.
  final List<EditorRow> rows;

  /// Whether More settings adds anything to it.
  bool get hasMore => rows.any((row) => row.more.isNotEmpty);

  /// Its rows while More settings is on ([all]) or off, leaving out a row
  /// none of whose controls show with the device's [values] (One-Shot's
  /// settings in Classic mode).
  List<EditorRow> shownRows({
    required bool all,
    Map<String, double> values = const {},
  }) => [
    for (final row in rows)
      if (row.shown(all: all).any((c) => editorShows(c, values))) row,
  ];
}

/// A device's modulation matrix as its modulation tab shows it: the amounts
/// of one source at a time, or every amount in use, on each of its pages
/// (Meld's two engines).
class EditorMatrix {
  /// Creates an [EditorMatrix].
  new({
    required this.sources,
    required this.rowsOf,
    this.pages = const [''],
    this.unoffered = const {},
  });

  /// What gives an amount, by its [EditorRow.label], in the order shown.
  final List<String> sources;

  /// Its pages, by the [EditorRow.label] of each page's button; one page
  /// with no name has no buttons.
  final List<String> pages;

  /// The sources that move only for controllers Segno does not read: an
  /// amount a preset has from them can be changed, and no new one is
  /// offered.
  final Set<String> unoffered;

  /// What source (one of [sources]) changes on page.
  final List<EditorRow> Function(String page, String source) rowsOf;

  /// Every control of [rowsOf].
  late final Map<String, EditorControl> controls = {
    for (final page in pages)
      for (final source in sources)
        for (final row in rowsOf(page, source))
          for (final control in row.controls) control.parameter: control,
  };

  /// The amounts on page that [shows] picks by their setting, the rows of
  /// each source named for it; a source with more than five goes on in rows
  /// with no name. An amount whose target is chosen (a picker just before
  /// it in [rowsOf], as Sampler's connections have) shows after its picker.
  List<EditorRow> where(String page, bool Function(String parameter) shows) => [
    for (final source in sources)
      if (_used(rowsOf(page, source), shows) case final used)
        for (var from = 0; from < used.length; from += 5)
          EditorRow(from == 0 ? source : '', [
            for (final (column, control) in used.skip(from).take(5).indexed)
              if (control.kind == EditorControlKind.picker)
                editorPicker(
                  control.parameter,
                  control.label,
                  column,
                  options: control.options,
                )
              else
                editorSlider(
                  control.parameter,
                  control.label,
                  column,
                  control.unit,
                  fromMiddle: true,
                ),
          ]),
  ];

  /// The amounts of [rows] that [shows] picks, each after its target's
  /// picker when it has one.
  static List<EditorControl> _used(
    List<EditorRow> rows,
    bool Function(String parameter) shows,
  ) {
    final controls = [for (final row in rows) ...row.controls];
    return [
      for (final (i, control) in controls.indexed)
        if (control.kind == EditorControlKind.slider &&
            shows(control.parameter)) ...[
          if (i > 0 && controls[i - 1].kind == EditorControlKind.picker)
            controls[i - 1],
          control,
        ],
    ];
  }
}

/// A device's sample slots as a slots tab shows them: a button for each,
/// and below them the rows of the one picked. Every slot has the same
/// settings, each named for its slot.
class EditorSlots {
  /// Creates an [EditorSlots].
  new({required this.keys, required this.rowsOf});

  /// The key that plays each slot, one for each slot.
  final List<int> keys;

  /// The rows of slot `slot` (0 to one less than the slots).
  final List<EditorRow> Function(int slot) rowsOf;

  /// Every control of [rowsOf].
  late final Map<String, EditorControl> controls = {
    for (var slot = 0; slot < keys.length; slot++)
      for (final row in rowsOf(slot))
        for (final control in row.shown(all: true)) control.parameter: control,
  };
}

/// Where the device editor puts each of one device's settings.
class DeviceEditorLayout {
  /// Creates a [DeviceEditorLayout].
  new(this.tabs);

  /// Its tabs, left to right.
  final List<EditorTab> tabs;

  /// Every control by the parameter it edits.
  late final Map<String, EditorControl> controls = {
    for (final tab in tabs) ...{
      for (final row in tab.rows)
        for (final control in row.shown(all: true)) control.parameter: control,
      for (final bar in tab.bars) bar.parameter: bar,
      ...?tab.matrix?.controls,
      ...?tab.slots?.controls,
    },
  };

  /// What moves each control in the device's modulation matrix, by the
  /// parameter it moves: each source with its amount, in the matrix's
  /// order. Wavetable's and Meld's amounts name what they move
  /// (`ModulationConnections/<target>/ModulationAmounts.<n>`); a matrix
  /// whose targets are picked (Simpler's) names none.
  late final Map<String, List<EditorModulation>> modulation = () {
    final byTarget = <String, List<EditorModulation>>{};
    for (final tab in tabs) {
      final matrix = tab.matrix;
      if (matrix == null) continue;
      for (final page in matrix.pages) {
        for (final source in matrix.sources) {
          for (final row in matrix.rowsOf(page, source)) {
            for (final control in row.controls) {
              final target = _modulationTarget
                  .firstMatch(control.parameter)
                  ?.group(1);
              if (target == null) continue;
              (byTarget[target] ??= []).add((
                source: source,
                amount: control,
                offered: !matrix.unoffered.contains(source),
              ));
            }
          }
        }
      }
    }
    return byTarget;
  }();

  static final _modulationTarget = RegExp(
    r'^ModulationConnections/(.+)/ModulationAmounts\.\d+$',
  );

  /// Whether setting [mode] (a mode) to [value] hides the control of
  /// [parameter].
  bool hides(EditorControl mode, int value, String parameter) {
    final shown = controls[parameter]?.shownWhen;
    return shown != null &&
        shown.name == mode.parameter &&
        !shown.values.contains(value);
  }
}

/// A source's amount on one control (InstrModulate): the source's
/// [EditorRow.label], its amount's control, and whether Segno reads the
/// source (an unoffered one keeps a preset's amount but is not offered).
typedef EditorModulation = ({
  String source,
  EditorControl amount,
  bool offered,
});

/// Whether [control] shows while the sound holds [values]: a mode's control
/// only in that mode.
bool editorShows(EditorControl control, Map<String, double> values) {
  final when = control.shownWhen;
  return when == null || when.values.contains((values[when.name] ?? 0).round());
}

/// The 22 synced rates of Drift, Meld and Collision, as fractions of a bar
/// of 4/4, slowest first.
const List<(int, int)> editorSyncedRates = [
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
EditorOptions syncedRateOptions([List<(int, int)> rates = editorSyncedRates]) =>
    (l10n) => [for (final (n, d) in rates) _syncedRateName(l10n, n, d)];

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

/// The 24 synced rates of Analog and Tension: 16 bars down by halves, each
/// dotted, straight and triplet (`lfo_beats` in `analog_voice.c`).
List<String> halvedRateOptions(AppLocalizations l10n) => [
  for (var halving = 0; halving < 8; halving++)
    if (halving <= 4
            ? l10n.deviceEditorSyncBars(16 >> halving)
            : '1/${1 << (halving - 4)}'
        case final note) ...[
      l10n.deviceEditorSyncDotted(note),
      note,
      l10n.deviceEditorSyncTriplet(note),
    ],
];

/// A slider at [column].
EditorControl editorSlider(
  String parameter,
  String label,
  int column,
  EditorUnit unit, {
  EditorScale scale = EditorScale.linear,
  double curve = 1,
  EditorKnob? knob,
  EditorShownWhen? shownWhen,
  bool fromMiddle = false,
}) => EditorControl(
  parameter,
  label,
  kind: EditorControlKind.slider,
  column: column,
  unit: unit,
  scale: scale,
  curve: curve,
  knob: knob,
  shownWhen: shownWhen,
  fromMiddle: fromMiddle,
);

/// A button opening a list of options, at [column].
EditorControl editorPicker(
  String parameter,
  String label,
  int column, {
  required EditorOptions options,
  EditorShownWhen? shownWhen,
}) => EditorControl(
  parameter,
  label,
  kind: EditorControlKind.picker,
  column: column,
  options: options,
  shownWhen: shownWhen,
);

/// A segmented selector at [column].
EditorControl editorSelector(
  String parameter,
  String label,
  int column,
  EditorOptions options, {
  int span = 1,
}) => EditorControl(
  parameter,
  label,
  kind: EditorControlKind.selector,
  column: column,
  options: options,
  span: span,
);

/// A check square at [column].
EditorControl editorCheck(String parameter, String label, int column) =>
    EditorControl(
      parameter,
      label,
      kind: EditorControlKind.check,
      column: column,
    );

/// Minus and plus at [column].
EditorControl editorStepper(
  String parameter,
  String label,
  int column,
  EditorUnit unit, {
  EditorShownWhen? shownWhen,
}) => EditorControl(
  parameter,
  label,
  kind: EditorControlKind.stepper,
  column: column,
  unit: unit,
  shownWhen: shownWhen,
);

/// [value] of a parameter over [min]..[max] as [control]'s slider
/// position, 0..1.
double editorPosition(
  EditorControl control,
  double value, {
  required double min,
  required double max,
}) {
  final v = value.clamp(min, max);
  final t = switch (control.scale) {
    EditorScale.linear => (v - min) / (max - min),
    EditorScale.log => math.log(v / min) / math.log(max / min),
    EditorScale.power => math.pow((v - min) / (max - min), 1 / control.curve),
  };
  return t.toDouble().clamp(0, 1);
}

/// [control]'s value at slider [position], 0..1, over [min]..[max].
double editorValueAt(
  EditorControl control,
  double position, {
  required double min,
  required double max,
}) {
  final t = position.clamp(0.0, 1.0);
  return switch (control.scale) {
    EditorScale.linear => min + (max - min) * t,
    EditorScale.log => min * math.pow(max / min, t),
    EditorScale.power => min + (max - min) * math.pow(t, control.curve),
  };
}

/// [value] as [unit] reads, in the engine's units.
String editorReadout(EditorUnit unit, double value) => switch (unit) {
  EditorUnit.percent => '${(value * 100).round()}%',
  EditorUnit.signedPercent => _signed((value * 100).round(), '%'),
  EditorUnit.hertz =>
    value >= 1000
        ? '${(value / 1000).toStringAsFixed(2)} kHz'
        : value >= 10
        ? '${value.round()} Hz'
        : '${value.toStringAsFixed(2)} Hz',
  EditorUnit.seconds =>
    value < 1
        ? '${(value * 1000).round()} ms'
        : value >= 100
        ? '${value.round()} s'
        : '${value.toStringAsFixed(2)} s',
  EditorUnit.decibels => _decibels(value),
  EditorUnit.ratio => '×${value.toStringAsFixed(2)}',
  EditorUnit.fineSemitones =>
    value.abs() < 0.005
        ? '0.00 st'
        : '${value > 0 ? '+' : '-'}${value.abs().toStringAsFixed(2)} st',
  EditorUnit.semitones => '${value.round()} st',
  EditorUnit.semitonesFrom12 => _signed(value.round() - 12, ' st'),
  EditorUnit.octavesInSemitones => '${(value * 12).toStringAsFixed(1)} st',
  EditorUnit.centsFromMiddle => _signed(((value - 0.5) * 100).round(), ' ct'),
  EditorUnit.percentFromMiddle => _signed(((value - 0.5) * 200).round(), '%'),
  EditorUnit.squaredTracking =>
    '${(100 * math.pow((value * 127).round() / 64, 2)).round()}%',
  EditorUnit.squaredDetune => editorReadout(
    EditorUnit.fineSemitones,
    3 * (2 * value - 1) * (2 * value - 1).abs(),
  ),
  EditorUnit.cents => _signed(value.round(), ' ct'),
  EditorUnit.milliseconds => editorReadout(EditorUnit.seconds, value / 1000),
  EditorUnit.decibelValue => '${_signed1(value)} dB',
  EditorUnit.percentPoints => '${value.round()}%',
  EditorUnit.signedPercentPoints => _signed(value.round(), '%'),
  EditorUnit.harmonic =>
    value < -1.5
        ? '0.125'
        : value < -0.5
        ? '0.25'
        : value < 0.5
        ? '0.5'
        : '${value.round()}',
  EditorUnit.amount =>
    value.abs() < 0.005
        ? '0.00'
        : '${value > 0 ? '+' : '-'}${value.abs().toStringAsFixed(2)}',
  EditorUnit.degrees => '${value.round()}°',
  EditorUnit.noteName => noteName(value.round()),
  EditorUnit.count || EditorUnit.option => '${value.round()}',
};

String _signed(int value, String unit) =>
    value > 0 ? '+$value$unit' : '$value$unit';

String _decibels(double gain) {
  if (gain <= 0) return '-∞ dB';
  return '${_signed1(20 * math.log(gain) / math.ln10)} dB';
}

/// [value] to one place, signed.
String _signed1(double value) {
  final text = value.abs().toStringAsFixed(1);
  if (text == '0.0') return text;
  return '${value > 0 ? '+' : '-'}$text';
}
