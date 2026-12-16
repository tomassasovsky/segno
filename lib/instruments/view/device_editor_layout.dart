import 'dart:math' as math;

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

  /// A plain whole number (octaves).
  count,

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
    this.span = 1,
    this.options = _noOptions,
    this.shownWhen,
  });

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

  /// A picker's or selector's option names by stored index.
  final EditorOptions options;

  /// The rate mode it belongs to: shown only while parameter `name` holds
  /// `value`.
  final ({String name, int value})? shownWhen;
}

/// One row of a tab: its name key ([AppLocalizations.deviceEditorRow]) and its
/// controls.
class EditorRow {
  /// Creates an [EditorRow].
  const new(this.label, this.controls);

  /// The name key.
  final String label;

  /// Its controls.
  final List<EditorControl> controls;
}

/// One tab: its name key ([AppLocalizations.deviceEditorTab]) and its rows.
class EditorTab {
  /// Creates an [EditorTab].
  const new(this.name, this.rows);

  /// The name key.
  final String name;

  /// Its rows, top to bottom.
  final List<EditorRow> rows;
}

/// Where the device editor puts each of one device's settings.
class DeviceEditorLayout {
  /// Creates a [DeviceEditorLayout].
  new(this.tabs);

  /// Its tabs, left to right.
  final List<EditorTab> tabs;

  /// Every control by the parameter it edits.
  late final Map<String, EditorControl> controls = {
    for (final tab in tabs)
      for (final row in tab.rows)
        for (final control in row.controls) control.parameter: control,
  };

  /// Whether setting [mode] (a rate mode) to [value] hides the control of
  /// [parameter].
  bool hides(EditorControl mode, int value, String parameter) {
    final shown = controls[parameter]?.shownWhen;
    return shown != null &&
        shown.name == mode.parameter &&
        shown.value != value;
  }
}

/// Whether [control] shows while the sound holds [values]: a rate control
/// only in its own rate mode.
bool editorShows(EditorControl control, Map<String, double> values) {
  final when = control.shownWhen;
  return when == null || (values[when.name] ?? 0).round() == when.value;
}

/// A slider at [column].
EditorControl editorSlider(
  String parameter,
  String label,
  int column,
  EditorUnit unit, {
  EditorScale scale = EditorScale.linear,
  double curve = 1,
  ({String name, int value})? shownWhen,
}) => EditorControl(
  parameter,
  label,
  kind: EditorControlKind.slider,
  column: column,
  unit: unit,
  scale: scale,
  curve: curve,
  shownWhen: shownWhen,
);

/// A button opening a list of options, at [column].
EditorControl editorPicker(
  String parameter,
  String label,
  int column, {
  required EditorOptions options,
  ({String name, int value})? shownWhen,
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
  EditorUnit unit,
) => EditorControl(
  parameter,
  label,
  kind: EditorControlKind.stepper,
  column: column,
  unit: unit,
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
  EditorUnit.count || EditorUnit.option => '${value.round()}',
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
