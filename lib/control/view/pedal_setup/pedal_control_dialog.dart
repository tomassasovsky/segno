import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/control_availability_view.dart';
import 'package:segno/control/view/control_value_readout.dart';
import 'package:segno/control/view/named_value_endpoint_choice.dart';
import 'package:segno/control/view/pedal_setup/external_control_target_list.dart';
import 'package:segno/control/view/pedal_setup/pedal_control.dart';
import 'package:segno/control/view/playback_endpoint_choice.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// What a [PedalControlDialog] was closed to do.
enum PedalControlRequest {
  /// Point the control at something else, keeping its rule.
  change,

  /// Drop the control.
  remove,
}

/// Opens [control] for editing. Every edit goes to [onChanged] as it is made;
/// the result is what is left to do once the dialog has closed, or `null`.
///
/// [latching] is whether the control is on a latching switch. [canChange] is
/// whether Change control is offered.
Future<PedalControlRequest?> showPedalControlDialog(
  BuildContext context, {
  required PedalControl control,
  required bool latching,
  required ValueChanged<PedalControl> onChanged,
  bool canChange = true,
}) => showDialog<PedalControlRequest>(
  context: context,
  barrierColor: context.surface.scrim.withValues(alpha: 0.86),
  builder: (context) => PedalControlDialog(
    control: control,
    latching: latching,
    onChanged: onChanged,
    canChange: canChange,
  ),
);

/// One control of a pedal: when an effect is on, the two values of a
/// parameter, or the range an expression pedal sweeps.
class PedalControlDialog extends StatefulWidget {
  /// Creates a [PedalControlDialog].
  const new({
    required this.control,
    required this.latching,
    required this.onChanged,
    this.canChange = true,
    super.key,
  });

  /// The control as it was when the dialog opened.
  final PedalControl control;

  /// Whether the switch is latching, which has no Held or Released.
  final bool latching;

  /// Takes each edit. It writes the page's draft, never the parameter:
  /// moving a value here changes no sound.
  final ValueChanged<PedalControl> onChanged;

  /// Whether Change control is offered.
  final bool canChange;

  @override
  State<PedalControlDialog> createState() => _PedalControlDialogState();
}

class _PedalControlDialogState extends State<PedalControlDialog> {
  late PedalControl _control = widget.control;

  static const double _width = 1120;
  static const double _pad = 40;

  void _write(PedalControl next) {
    setState(() => _control = next);
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final labels = PedalControlLabels.watch(context, _control);
    final title = l10n.actionScoped(labels.destination, labels.name);
    return Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: SizedBox.fromSize(
          size: kLoopPenSize,
          child: Center(
            child: Semantics(
              container: true,
              scopesRoute: true,
              namesRoute: true,
              explicitChildNodes: true,
              label: title,
              child: Material(
                key: const Key('pedal_control_dialog'),
                color: surface.card,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                  side: BorderSide(color: surface.borderStrong),
                ),
                clipBehavior: Clip.antiAlias,
                child: SizedBox(
                  width: _width,
                  child: Padding(
                    padding: const EdgeInsets.all(_pad),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          height: 40,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: AppText(
                              title,
                              key: const Key('pedal_control_title'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: surface.textPrimary,
                                fontSize: 30,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 28),
                        if (!labels.available)
                          _RuleLabel(
                            l10n.expressionUnavailableNote,
                            color: surface.warning,
                          )
                        else
                          switch (_control) {
                            PedalActivation(:final activation) =>
                              _ActivationRule(
                                activation: activation,
                                latching: widget.latching,
                                onChanged: (next) =>
                                    _write(PedalActivation(next)),
                              ),
                            PedalParameter(:final parameter) => _ParameterRule(
                              name: labels.name,
                              parameter: parameter,
                              blocked: labels.blocked,
                              latching: widget.latching,
                              onChanged: (next) => _write(PedalParameter(next)),
                            ),
                            PedalSweep(:final mapping) => _RangeRule(
                              name: labels.name,
                              mapping: mapping,
                              blocked: labels.blocked,
                              onChanged: (next) => _write(PedalSweep(next)),
                            ),
                          },
                        const SizedBox(height: 36),
                        _DialogButtons(canChange: widget.canChange),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Change control, Remove and Done.
class _DialogButtons extends StatelessWidget {
  const new({required this.canChange});

  final bool canChange;

  static const double _height = 56;
  static const double _fontSize = 21;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final navigator = Navigator.of(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      spacing: context.spacing.lg,
      children: [
        if (canChange)
          LoopOutlinedButton(
            key: const Key('external_change_control'),
            width: 197,
            height: _height,
            fontSize: _fontSize,
            label: l10n.expressionChangeControl,
            onTap: () => navigator.pop(PedalControlRequest.change),
          ),
        LoopOutlinedButton(
          key: const Key('external_remove_control'),
          width: 123,
          height: _height,
          fontSize: _fontSize,
          label: l10n.expressionRemoveControl,
          onTap: () => navigator.pop(PedalControlRequest.remove),
        ),
        LoopOutlinedButton(
          key: const Key('pedal_control_done'),
          width: 97,
          height: _height,
          fontSize: _fontSize,
          tone: LoopButtonTone.accent,
          label: l10n.done,
          onTap: navigator.pop,
        ),
      ],
    );
  }
}

/// The line over a rule: what the rule is, why its values cannot be edited,
/// or that the control is gone.
class _RuleLabel extends StatelessWidget {
  const new(this.text, {this.color});

  final String text;

  /// The text's colour, or `null` for the secondary one.
  final Color? color;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 26,
    child: Align(
      alignment: Alignment.centerLeft,
      child: AppText(
        text,
        key: const Key('pedal_control_label'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: color ?? context.surface.textSecondary,
          fontSize: 21,
        ),
      ),
    ),
  );
}

/// When an effect is on: one of the four conditions, and what it means.
class _ActivationRule extends StatelessWidget {
  const new({
    required this.activation,
    required this.latching,
    required this.onChanged,
  });

  final ExternalActivation activation;
  final bool latching;
  final ValueChanged<ExternalActivation> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _RuleLabel(l10n.externalActiveWhen),
        const SizedBox(height: 16),
        Row(
          spacing: context.spacing.sm,
          children: [
            for (final value in ExternalCondition.values)
              LoopChoiceButton(
                key: Key('external_condition_${value.name}'),
                label: conditionLabel(l10n, value),
                selected: value == activation.condition,
                // A latching switch never says how long a foot stayed on it:
                // the two conditions that ask are offered and refused, not
                // hidden, so the rule reads the same on either switch.
                enabled: !(latching && value.readsContact),
                onTap: () => onChanged(activation.withCondition(value)),
                width: 254,
                height: 56,
                fontSize: 21,
              ),
          ],
        ),
        const SizedBox(height: 16),
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 28),
          child: Align(
            alignment: Alignment.centerLeft,
            heightFactor: 1,
            child: AppText(
              latching
                  ? l10n.externalConditionLatchingNote
                  : switch (activation.condition) {
                      ExternalCondition.on ||
                      ExternalCondition.off => l10n.externalConditionToggleNote,
                      ExternalCondition.held => l10n.externalConditionHeldNote,
                      ExternalCondition.released =>
                        l10n.externalConditionReleasedNote,
                    },
              key: const Key('external_condition_note'),
              style: TextStyle(
                color: context.surface.textSecondary,
                fontSize: 19,
                height: 28 / 19,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// What a switch sets a parameter to: by press or by contact, and the two
/// values.
class _ParameterRule extends StatelessWidget {
  const new({
    required this.name,
    required this.parameter,
    required this.blocked,
    required this.latching,
    required this.onChanged,
  });

  final String name;
  final ExternalParameter parameter;
  final String? blocked;
  final bool latching;
  final ValueChanged<ExternalParameter> onChanged;

  void _reset(BuildContext context, {required bool active}) =>
      context.read<ControlCubit>().resetExternalParameter(
        parameter,
        active: active,
        owned: controlAvailability(context).owned,
        onReset: onChanged,
      );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final held = parameter.condition == ExternalValueCondition.heldReleased;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _RuleLabel(blocked ?? l10n.externalButtonValues),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (final value in ExternalValueCondition.values)
              LoopChoiceButton(
                key: Key('external_value_condition_${value.name}'),
                label: switch (value) {
                  ExternalValueCondition.onOff => l10n.externalValueOnOff,
                  ExternalValueCondition.heldReleased =>
                    l10n.externalValueHeldReleased,
                },
                selected: value == parameter.condition,
                enabled:
                    !(latching && value == ExternalValueCondition.heldReleased),
                onTap: () => onChanged(parameter.copyWith(condition: value)),
                width: 515,
                height: 56,
                fontSize: 21,
              ),
          ],
        ),
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _ValueControl(
              id: 'external_value_inactive',
              name: held
                  ? l10n.externalConditionReleased
                  : l10n.externalConditionOff,
              control: name,
              target: parameter.target,
              value: parameter.inactive,
              enabled: blocked == null,
              onChanged: (value) =>
                  onChanged(parameter.copyWith(inactive: value)),
              onReset: () => _reset(context, active: false),
            ),
            _ValueControl(
              id: 'external_value_active',
              name: held
                  ? l10n.externalConditionHeld
                  : l10n.externalConditionOn,
              control: name,
              target: parameter.target,
              value: parameter.active,
              enabled: blocked == null,
              onChanged: (value) =>
                  onChanged(parameter.copyWith(active: value)),
              onReset: () => _reset(context, active: true),
            ),
          ],
        ),
      ],
    );
  }
}

/// The range an expression pedal sweeps a parameter over.
class _RangeRule extends StatelessWidget {
  const new({
    required this.name,
    required this.mapping,
    required this.blocked,
    required this.onChanged,
  });

  final String name;
  final ExpressionMapping mapping;
  final String? blocked;
  final ValueChanged<ExpressionMapping> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final top = mapping.target.mappingTop;
    // The range a control has when it is first added.
    final fresh = ExpressionMapping(target: mapping.target);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _RuleLabel(blocked ?? l10n.expressionRange),
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _ValueControl(
              id: 'expression_endpoint_heel',
              name: l10n.expressionHeel,
              control: name,
              target: mapping.target,
              value: mapping.heel,
              max: top,
              enabled: blocked == null,
              onChanged: (value) => onChanged(mapping.copyWith(heel: value)),
              onReset: () => onChanged(mapping.copyWith(heel: fresh.heel)),
            ),
            _ValueControl(
              id: 'expression_endpoint_toe',
              name: l10n.expressionToe,
              control: name,
              target: mapping.target,
              value: mapping.toe,
              max: top,
              enabled: blocked == null,
              onChanged: (value) => onChanged(mapping.copyWith(toe: value)),
              onReset: () => onChanged(mapping.copyWith(toe: fresh.toe)),
            ),
          ],
        ),
      ],
    );
  }
}

/// One value of a rule: its name, its readout, and what moves it.
class _ValueControl extends StatelessWidget {
  const new({
    required this.id,
    required this.name,
    required this.control,
    required this.target,
    required this.value,
    required this.enabled,
    required this.onChanged,
    required this.onReset,
    this.max = 1,
  });

  /// The widget-key prefix.
  final String id;

  /// What this value is called: Heel, On, Released.
  final String name;

  /// The parameter's name, for a screen reader.
  final String control;

  final ControlValueTarget target;
  final double value;

  /// The highest value it can be given.
  final double max;
  final bool enabled;
  final ValueChanged<double> onChanged;

  /// Puts a slider back where adding the control starts it.
  final VoidCallback onReset;

  static const double _width = 500;

  /// The nearest position that is one of the target's own choices.
  double _snapped(double value) => switch (target) {
    final RecordLengthValueTarget length => length.fromDomain(
      length.toDomain(value),
    ),
    final RecordTimingValueTarget timing => timing.fromDomain(
      timing.toDomain(value),
    ),
    _ => value,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    return SizedBox(
      width: _width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 29,
            child: Row(
              children: [
                Expanded(
                  child: AppText(
                    name,
                    maxLines: 1,
                    style: TextStyle(
                      color: surface.textPrimary,
                      fontSize: 24,
                      height: 29 / 24,
                    ),
                  ),
                ),
                AppText(
                  controlValueReadout(l10n, target, value),
                  key: Key('${id}_label'),
                  style: TextStyle(
                    color: surface.textSecondary,
                    fontSize: 18,
                    height: 22 / 18,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          switch (target) {
            ClickModeValueTarget() ||
            CountInValueTarget() => NamedValueEndpointChoice(
              target: target,
              value: value,
              width: _width,
              enabled: enabled,
              keyPrefix: id,
              onChanged: onChanged,
            ),
            OneShotValueTarget() => PlaybackEndpointChoice(
              value: value,
              width: _width,
              enabled: enabled,
              keyPrefix: id,
              onChanged: onChanged,
            ),
            _ => LoopSlider(
              key: Key(id),
              value: value,
              width: _width,
              trackHeight: 48,
              semanticLabel: '$control $name',
              semanticValueBuilder: (normalized) =>
                  controlValueReadout(l10n, target, normalized),
              enabled: enabled,
              max: max,
              keyboardStep: switch (target) {
                RecordLengthValueTarget() => 1 / 64,
                RecordTimingValueTarget() => 1 / 6,
                _ => 0.01,
              },
              onChanged: (next) => onChanged(_snapped(next)),
              // The exact opening value, which may sit between two choices.
              onEditCancel: onChanged,
              onDoubleTap: onReset,
            ),
          },
        ],
      ),
    );
  }
}
