import 'package:equatable/equatable.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_target.dart';

/// What one external input event did, so the main screen can report it
/// without combining separate events.
///
/// Only actions that ran and target changes that landed are included. A
/// refusal has its own notice, and the built-in pedal reports nothing.
final class ExternalFeedback extends Equatable {
  /// Creates feedback for one external input event.
  new({
    Iterable<ExternalActionResult> actions = const [],
    Map<FxBindingTarget, bool> powers = const {},
    Map<ControlValueTarget, double> values = const {},
  }) : actions = List.unmodifiable(actions),
       powers = Map.unmodifiable(powers),
       values = Map.unmodifiable(values);

  /// Assigned actions that completed successfully, in dispatch order.
  final List<ExternalActionResult> actions;

  /// Effects turned on (`true`) or off.
  final Map<FxBindingTarget, bool> powers;

  /// Values written, normalized as the control's editor shows them.
  final Map<ControlValueTarget, double> values;

  /// Whether this event reported no successful outcome.
  bool get isEmpty => actions.isEmpty && powers.isEmpty && values.isEmpty;

  /// The number of targets changed by this event.
  int get targetCount => powers.length + values.length;

  @override
  List<Object?> get props => [actions, powers, values];
}

/// One assigned action that completed as part of an external input event.
final class ExternalActionResult extends Equatable {
  /// Creates an [ExternalActionResult].
  const new(this.action, this.channels);

  /// The action, as the assignment names it.
  final ControlAction action;

  /// The tracks it reached, used to name Selected-track actions.
  final List<int> channels;

  @override
  List<Object?> get props => [action, channels];
}
