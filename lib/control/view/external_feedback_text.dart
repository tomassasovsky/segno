import 'package:flutter/foundation.dart' show listEquals;
import 'package:looper_repository/looper_repository.dart'
    show FxAddress, FxStage;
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
import 'package:settings_repository/settings_repository.dart' show FadeUnit;

/// One target an external event changed: its name, its value, and the
/// track it belongs to with its name on that track's column (SEG-230).
typedef ExternalFeedbackRow = ({
  String label,
  String value,
  int? channel,
  String? short,
});

/// What the app says when an external input event lands.
///
/// A multi-target event has a concise heading; a single action or target
/// keeps its existing top-bar wording. Every changed target is a row, so a
/// track's value can show on its column. An effect or a value is named from
/// [rig], as the control catalogue names it; a Fade time reads in [fadeUnit].
({String title, String? body, List<ExternalFeedbackRow> rows})
externalFeedbackText(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlRig rig,
  ExternalFeedback feedback, {
  required FadeUnit fadeUnit,
}) {
  final rows = <ExternalFeedbackRow>[
    for (final MapEntry(key: target, :value) in feedback.powers.entries)
      (
        label: _powerName(l10n, trackNames, rig, target),
        value: value ? l10n.externalConditionOn : l10n.externalConditionOff,
        channel: _trackOf(target.address),
        short: expressionActivationName(l10n, rig, target),
      ),
    for (final MapEntry(key: target, :value) in feedback.values.entries)
      (
        label: _valueName(l10n, trackNames, rig, target),
        value: controlValueReadout(l10n, target, value, fadeUnit: fadeUnit),
        channel: _valueTrack(target),
        short: expressionRowName(l10n, trackNames, rig, target),
      ),
  ];
  assert(
    listEquals(
      rows.map((row) => row.channel).toList(),
      externalFeedbackTracks(feedback),
    ),
    'Rows follow externalFeedbackTracks.',
  );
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
      rows: rows,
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

  final row = rows.single;
  return (title: row.label, body: row.value, rows: rows);
}

/// The track each changed target of [feedback] belongs to, in the order of
/// [externalFeedbackText]'s rows: the effects turned on or off, then the
/// values; null for a target no track owns.
List<int?> externalFeedbackTracks(ExternalFeedback feedback) => [
  for (final target in feedback.powers.keys) _trackOf(target.address),
  for (final target in feedback.values.keys) _valueTrack(target),
];

/// The track an effect sits on, when it is on one.
int? _trackOf(FxAddress address) => switch (address.stage) {
  FxStage.track || FxStage.loop => address.index,
  FxStage.input || FxStage.output || FxStage.allTracks => null,
};

/// The track a value belongs to, when it is a track's.
int? _valueTrack(ControlValueTarget target) => switch (target) {
  TrackVolumeTarget(:final channel) ||
  LaneVolumeTarget(:final channel) ||
  TrackPanTarget(:final channel) ||
  TrackDecayTarget(:final channel) ||
  TrackOneShotTarget(:final channel) ||
  TrackRecordLengthTarget(:final channel) ||
  TrackRecordTimingTarget(:final channel) ||
  TrackFadeTarget(:final channel) => channel,
  FxParamTarget(:final address) => _trackOf(address),
  _ => null,
};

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
