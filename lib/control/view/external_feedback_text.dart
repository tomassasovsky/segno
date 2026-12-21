import 'package:segno/control/binding/binding_labels.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/expression_catalogue.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/model/external_feedback.dart';
import 'package:segno/control/view/control_value_readout.dart';
import 'package:segno/l10n/l10n.dart';

/// What the app says when an external input event lands.
///
/// A multi-target event has a concise heading and one named result row per
/// target. A single action or target keeps its existing top-bar wording.
/// An effect or a value is named from [rig], as the control catalogue names
/// it.
({String title, String? body, List<({String label, String value})> rows})
externalFeedbackText(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlRig rig,
  ExternalFeedback feedback,
) {
  if (feedback.targetCount > 1) {
    final actions = feedback.actions
        .map(
          (action) => _actionText(
            l10n,
            trackNames,
            rig,
            action.action,
            action.channels,
          ),
        )
        .join(' · ');
    return (
      title: actions.isEmpty
          ? l10n.externalFeedbackBatchTitle(feedback.targetCount)
          : l10n.externalFeedbackBatchWithAction(actions, feedback.targetCount),
      body: null,
      rows: [
        for (final entry in feedback.powers.entries)
          (
            label: _powerName(l10n, trackNames, rig, entry.key),
            value: entry.value
                ? l10n.externalConditionOn
                : l10n.externalConditionOff,
          ),
        for (final entry in feedback.values.entries)
          (
            label: _valueName(l10n, trackNames, rig, entry.key),
            value: controlValueReadout(l10n, entry.key, entry.value),
          ),
      ],
    );
  }

  if (feedback.actions.isNotEmpty) {
    final action = feedback.actions.first;
    return (
      title: _actionText(l10n, trackNames, rig, action.action, action.channels),
      body: null,
      rows: const [],
    );
  }

  if (feedback.powers.entries.firstOrNull case MapEntry(
    key: final target,
    :final value,
  )) {
    return (
      title: _powerName(l10n, trackNames, rig, target),
      body: value ? l10n.externalConditionOn : l10n.externalConditionOff,
      rows: const [],
    );
  }

  final MapEntry(key: target, :value) = feedback.values.entries.first;
  return (
    title: _valueName(l10n, trackNames, rig, target),
    body: controlValueReadout(l10n, target, value),
    rows: const [],
  );
}

/// The action, with the track it hit when it acts on the selected one: a
/// Selected-track Undo reads as that track's Undo.
String _actionText(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlRig rig,
  ControlAction action,
  List<int> channels,
) {
  final hit = channels.length == 1 ? channels.single : null;
  return switch (action) {
    TrackOperationAction(:final operation, scope: SelectedTrackScope())
        when hit != null =>
      controlActionLabel(
        l10n,
        trackNames,
        TrackOperationAction(operation: operation, scope: FixedTrackScope(hit)),
      ),
    CommandAction() when hit != null => l10n.actionScoped(
      l10n.trackName(trackNames, hit),
      controlActionLabel(l10n, trackNames, action),
    ),
    _ => controlActionLabel(
      l10n,
      trackNames,
      action,
      instruments: rig.instrumentNames,
    ),
  };
}

/// An effect, rack or chain, after the place it sits.
String _powerName(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlRig rig,
  FxBindingTarget target,
) => l10n.actionScoped(
  fxStageLabel(l10n, trackNames, target.address),
  expressionActivationName(l10n, rig, target),
);

/// A value, after the place it belongs to, as the Expression editor names it.
String _valueName(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlRig rig,
  ControlValueTarget target,
) {
  final place = expressionTargetName(l10n, trackNames, rig, target).destination;
  final row = expressionRowName(l10n, trackNames, rig, target);
  return row == place ? row : l10n.actionScoped(place, row);
}
