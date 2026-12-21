import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/binding/binding_labels.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/expression_catalogue.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/view/control_availability_view.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/fx_art.dart';

/// One thing a pedal drives: a CTRL jack's, or a built-in pedal's in FX
/// mode.
sealed class PedalControl {
  const new();

  /// What [jack] drives: its expression pedal's sweeps, or the effects and
  /// then the parameters of its switch [button], each in the order added.
  static List<PedalControl> of(ExternalJackSetup jack, {required int button}) {
    if (jack.type == ExternalJackType.expression) {
      return [
        for (final mapping in jack.expression.mappings) PedalSweep(mapping),
      ];
    }
    return ofControls(
      jack.switchAt(button)?.controls ?? ExternalControls.empty,
    );
  }

  /// The effects and then the parameters of a switch's [controls], each in
  /// the order added.
  static List<PedalControl> ofControls(ExternalControls controls) => [
    for (final activation in controls.activations) PedalActivation(activation),
    for (final parameter in controls.parameters) PedalParameter(parameter),
  ];

  /// What is driven. No two controls of one switch or pedal share a target.
  Object get target;

  /// A copy of [jack] with this control in place of the one on the same
  /// target, on its switch [button] or its expression pedal.
  ExternalJackSetup writtenTo(ExternalJackSetup jack, {required int button}) =>
      switch (this) {
        PedalSweep(:final mapping) => jack.copyWith(
          expression: jack.expression.withMapping(mapping),
        ),
        _ => _withControls(jack, button, appliedTo),
      };

  /// A copy of [jack] without this control.
  ExternalJackSetup removedFrom(
    ExternalJackSetup jack, {
    required int button,
  }) => switch (this) {
    PedalSweep(:final mapping) => jack.copyWith(
      expression: jack.expression.withoutMapping(mapping.target),
    ),
    _ => _withControls(jack, button, takenFrom),
  };

  /// A copy of a switch's [controls] with this control in place of the one
  /// on the same target. A sweep is not a switch's control, and changes
  /// nothing.
  ExternalControls appliedTo(ExternalControls controls) => switch (this) {
    PedalActivation(:final activation) => controls.withActivation(activation),
    PedalParameter(:final parameter) => controls.withParameter(parameter),
    PedalSweep() => controls,
  };

  /// A copy of a switch's [controls] without this control.
  ExternalControls takenFrom(ExternalControls controls) => switch (this) {
    PedalActivation(:final activation) => controls.withoutActivation(
      activation.target,
    ),
    PedalParameter(:final parameter) => controls.withoutParameter(
      parameter.target,
    ),
    PedalSweep() => controls,
  };

  static ExternalJackSetup _withControls(
    ExternalJackSetup jack,
    int button,
    ExternalControls Function(ExternalControls controls) edit,
  ) {
    final setup = jack.switchAt(button);
    if (setup == null) return jack;
    return jack.withSwitch(
      button,
      setup.copyWith(controls: edit(setup.controls)),
    );
  }
}

/// An effect a switch turns on and off.
final class PedalActivation extends PedalControl {
  /// Creates a [PedalActivation].
  const new(this.activation);

  /// The effect, and when it is on.
  final ExternalActivation activation;

  @override
  FxBindingTarget get target => activation.target;
}

/// A parameter a switch sets to one of two values.
final class PedalParameter extends PedalControl {
  /// Creates a [PedalParameter].
  const new(this.parameter);

  /// The parameter and its two values.
  final ExternalParameter parameter;

  @override
  ControlValueTarget get target => parameter.target;
}

/// A parameter an expression pedal sweeps.
final class PedalSweep extends PedalControl {
  /// Creates a [PedalSweep].
  const new(this.mapping);

  /// The parameter and its range.
  final ExpressionMapping mapping;

  @override
  ControlValueTarget get target => mapping.target;
}

/// How a [PedalControl] reads on the rig as it is now.
class PedalControlLabels {
  /// Creates a [PedalControlLabels].
  const new({
    required this.destination,
    required this.name,
    required this.available,
    required this.blocked,
    required this.art,
  });

  /// Reads [control] from the cubits over [context], which rebuilds when
  /// they change.
  factory watch(BuildContext context, PedalControl control) {
    final l10n = context.l10n;
    final availability = controlAvailability(context, watch: true);
    final names = context.watch<TracksCubit>().state.names;
    final rig = availability.rig;
    final target = control.target;
    final (destination, name, blocked) = switch (control) {
      PedalActivation(:final target) => (
        fxStageLabel(l10n, names, target.address),
        expressionActivationName(l10n, rig, target),
        null,
      ),
      PedalParameter(:final target) || PedalSweep(:final target) => (
        expressionTargetName(l10n, names, rig, target).destination,
        expressionRowName(l10n, names, rig, target),
        controlEditBlockLabel(l10n, availability.blockedBy(target)),
      ),
    };
    return PedalControlLabels(
      destination: destination,
      name: name,
      available: availability.resolves(target),
      blocked: blocked,
      art: expressionTargetArt(rig, target),
    );
  }

  /// Where the control lives.
  final String destination;

  /// What it is there.
  final String name;

  /// Whether the rig still has it. A control that lost its effect keeps its
  /// place and says so; it is never repointed at whatever replaced it.
  final bool available;

  /// Why its values cannot be edited right now, or `null`. The control still
  /// works, and keeps the values it has.
  final String? blocked;

  /// The picture of the effect it belongs to, or `null`.
  final FxArt? art;
}
