import 'package:controller_repository/controller_repository.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/view/control_value_readout.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:settings_repository/settings_repository.dart' show FadeUnit;

/// How one thing a mapping drives reads in the editor.
class MidiDestination {
  /// Creates a [MidiDestination].
  const new({
    required this.control,
    required this.label,
    required this.available,
    this.disabledReason,
    this.conflict,
    this.activation = false,
    this.effectRemoved = false,
  });

  /// The control.
  final MidiControl control;

  /// What it is called.
  final String label;

  /// Whether the rig still has it. A missing one keeps its row, to be
  /// repaired or removed, and is never quietly repointed.
  final bool available;

  /// Temporary owner lock on an otherwise valid saved target.
  final String? disabledReason;

  /// Why the mapping cannot be saved with this control as it is, or `null`.
  final String? conflict;

  /// Whether this control switches an effect rather than sweeping a value.
  final bool activation;

  /// Whether it was on an effect that is not in its chain any more. [label]
  /// then says where that effect was.
  final bool effectRemoved;

  /// The value it moves, or `null` for an action, an effect's switch or one
  /// this build does not read.
  ControlValueTarget? get target => ControlValueTarget.tryParse(control.key);

  /// The highest position its range can reach.
  double get top => target?.mappingTop ?? 1;

  /// [position] of its range in the units of what it changes, a Fade time's
  /// being [fadeUnit].
  String readout(
    AppLocalizations l10n,
    double position, {
    required FadeUnit fadeUnit,
  }) {
    if (activation) {
      return position >= 0.5
          ? l10n.externalConditionOn
          : l10n.externalConditionOff;
    }
    final target = this.target;
    return target == null
        ? '${(position * 100).round()}%'
        : controlValueReadout(l10n, target, position, fadeUnit: fadeUnit);
  }
}

/// The two ends of a value's range, as the mapping's behavior names them.
///
/// A Program writes one value, so it has only the high end.
({String? low, String high}) midiRangeCaptions(
  AppLocalizations l10n,
  MidiBehavior behavior, {
  required bool program,
}) {
  if (program) return (low: null, high: l10n.midiRangeValue);
  return switch (behavior) {
    MidiBehavior.continuous ||
    MidiBehavior.trigger => (low: l10n.midiRangeLow, high: l10n.midiRangeHigh),
    MidiBehavior.toggle => (
      low: l10n.externalConditionOff,
      high: l10n.externalConditionOn,
    ),
    MidiBehavior.momentary => (
      low: l10n.externalConditionReleased,
      high: l10n.externalConditionHeld,
    ),
  };
}
