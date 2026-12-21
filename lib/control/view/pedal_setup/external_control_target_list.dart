import 'package:material_ui/material_ui.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/expression_catalogue.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/view/pedal_setup/control_row_list.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/theme/theme.dart';

/// A stable key fragment for a control's [target]: an activation and a
/// parameter never share one, and neither is a hash.
String externalControlKey(Object target) => switch (target) {
  final FxBindingTarget activation => 'a${activation.canonicalString()}',
  final ControlValueTarget parameter => 'p${parameter.canonicalString()}',
  _ => '$target',
};

/// What a condition is called.
String conditionLabel(AppLocalizations l10n, ExternalCondition condition) =>
    switch (condition) {
      ExternalCondition.on => l10n.externalConditionOn,
      ExternalCondition.off => l10n.externalConditionOff,
      ExternalCondition.held => l10n.externalConditionHeld,
      ExternalCondition.released => l10n.externalConditionReleased,
    };

/// Pick one control on a destination: its effects to turn on and off, then
/// its parameters, in one list.
class ExternalControlTargetList extends StatelessWidget {
  /// Creates an [ExternalControlTargetList].
  const new({
    required this.destination,
    required this.taken,
    required this.onActivation,
    required this.onParameter,
    this.replacing,
    super.key,
  });

  /// The destination whose controls these are.
  final ExpressionDestination destination;

  /// The targets this button already drives, offered and refused.
  final Set<Object> taken;

  /// The target being replaced, or `null` when adding one. The list then
  /// offers only its kind, an effect or a parameter.
  final Object? replacing;

  /// Chooses an effect.
  final ValueChanged<ExpressionActivation> onActivation;

  /// Chooses a parameter.
  final ValueChanged<ExpressionControl> onParameter;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final entries =
        <
          ({
            Object target,
            String name,
            FxArt? art,
            String? disabledReason,
            VoidCallback pick,
          })
        >[
          for (final activation in destination.activations)
            if (replacing == null || replacing is FxBindingTarget)
              (
                target: activation.target,
                name: l10n.externalActivationRow(activation.label),
                art: activation.art,
                disabledReason: null,
                pick: () => onActivation(activation),
              ),
          // One flat list, with no section headings to say which effect a
          // parameter belongs to — so the row says it, unless the group IS the
          // destination (a track's own fader needs no second name).
          for (final group in destination.groups)
            for (final control in group.controls)
              if (replacing == null || replacing is ControlValueTarget)
                (
                  target: control.target,
                  name: group.label == destination.label
                      ? control.label
                      : '${group.label} · ${control.label}',
                  art: control.art,
                  disabledReason: control.disabledReason,
                  pick: () => onParameter(control),
                ),
        ];
    if (entries.isEmpty) {
      return Align(
        alignment: Alignment.topLeft,
        child: AppText(
          l10n.expressionNoControls,
          style: TextStyle(
            color: surface.textSecondary,
            fontSize: 26,
            height: 1.3,
          ),
        ),
      );
    }
    return ControlRowList(
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[index];
        return ControlRowTile(
          key: Key('external_pick_${externalControlKey(entry.target)}'),
          destination: destination.label,
          name: entry.name,
          art: entry.art,
          taken: taken.contains(entry.target),
          enabled: entry.disabledReason == null,
          value: entry.disabledReason,
          onTap: entry.pick,
        );
      },
    );
  }
}
