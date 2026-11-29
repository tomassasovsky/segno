import 'package:equatable/equatable.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_target.dart';

/// What an external control (a CTRL-jack pedal or a MIDI control) just did,
/// so the top bar can say so (SEG-116).
///
/// External controls have no LEDs and no face on screen: without this a
/// press that worked shows nothing unless its result happens to be visible.
/// Only work that landed is reported. A refusal has its own notice, and the
/// built-in pedal reports nothing.
sealed class ExternalFeedback extends Equatable {
  const new();
}

/// An assigned [action] ran on [channels], the tracks it reached.
final class ExternalActionDone extends ExternalFeedback {
  /// Creates an [ExternalActionDone].
  const new(this.action, this.channels);

  /// The action, as the assignment names it.
  final ControlAction action;

  /// The tracks it reached: a Selected-track action names the track it hit.
  final List<int> channels;

  @override
  List<Object?> get props => [action, channels];
}

/// What a control set: effects turned on or off ([powers]) and values
/// written ([values], each the normalized value its editor shows).
///
/// Both keep the order the control lists them in, so the first is the one
/// the top bar names.
final class ExternalControlsSet extends ExternalFeedback {
  /// Creates an [ExternalControlsSet].
  const new({this.powers = const {}, this.values = const {}});

  /// The effects turned on (`true`) or off.
  final Map<FxBindingTarget, bool> powers;

  /// The values written, normalized as the control's editor reads them.
  final Map<ControlValueTarget, double> values;

  /// Whether it set nothing.
  bool get isEmpty => powers.isEmpty && values.isEmpty;

  /// How many targets it set.
  int get count => powers.length + values.length;

  @override
  List<Object?> get props => [powers, values];
}
