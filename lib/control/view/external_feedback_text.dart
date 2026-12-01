import 'package:segno/control/binding/binding_labels.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/model/external_feedback.dart';
import 'package:segno/control/view/control_value_readout.dart';
import 'package:segno/l10n/l10n.dart';

/// What the app says when an external input event lands.
///
/// A multi-target event has a concise heading and one named result row per
/// target. A single action or target keeps its existing top-bar wording.
({String title, String? body, List<({String label, String value})> rows})
externalFeedbackText(
  AppLocalizations l10n,
  List<String> trackNames,
  ExternalFeedback feedback, {
  required String Function(FxBindingTarget target) activationName,
  required String Function(ControlValueTarget target) valuePlace,
  required String Function(ControlValueTarget target) valueRow,
}) {
  if (feedback.targetCount > 1) {
    final actions = feedback.actions
        .map(
          (action) =>
              _actionText(l10n, trackNames, action.action, action.channels),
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
            label: _powerName(l10n, trackNames, activationName, entry.key),
            value: entry.value
                ? l10n.externalConditionOn
                : l10n.externalConditionOff,
          ),
        for (final entry in feedback.values.entries)
          (
            label: _valueName(l10n, valuePlace, valueRow, entry.key),
            value: controlValueReadout(l10n, entry.key, entry.value),
          ),
      ],
    );
  }

  if (feedback.actions.isNotEmpty) {
    final action = feedback.actions.first;
    return (
      title: _actionText(l10n, trackNames, action.action, action.channels),
      body: null,
      rows: const [],
    );
  }

  if (feedback.powers.entries.firstOrNull case MapEntry(
    key: final target,
    :final value,
  )) {
    return (
      title: _powerName(l10n, trackNames, activationName, target),
      body: value ? l10n.externalConditionOn : l10n.externalConditionOff,
      rows: const [],
    );
  }

  final MapEntry(key: target, :value) = feedback.values.entries.first;
  return (
    title: _valueName(l10n, valuePlace, valueRow, target),
    body: controlValueReadout(l10n, target, value),
    rows: const [],
  );
}

/// The action, with the track it hit when it acts on the selected one: a
/// Selected-track Undo reads as that track's Undo.
String _actionText(
  AppLocalizations l10n,
  List<String> trackNames,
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
    _ => controlActionLabel(l10n, trackNames, action),
  };
}

/// An effect, rack or chain, after the place it sits.
String _powerName(
  AppLocalizations l10n,
  List<String> trackNames,
  String Function(FxBindingTarget target) activationName,
  FxBindingTarget target,
) => l10n.actionScoped(
  fxStageLabel(l10n, trackNames, target.address),
  activationName(target),
);

/// A value, after the place it belongs to, as the Expression editor names it.
String _valueName(
  AppLocalizations l10n,
  String Function(ControlValueTarget target) valuePlace,
  String Function(ControlValueTarget target) valueRow,
  ControlValueTarget target,
) {
  final place = valuePlace(target);
  final row = valueRow(target);
  return row == place ? row : l10n.actionScoped(place, row);
}
