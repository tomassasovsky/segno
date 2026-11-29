import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/binding_labels.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/expression_catalogue.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/model/external_feedback.dart';
import 'package:segno/control/view/control_value_readout.dart';
import 'package:segno/l10n/l10n.dart';

/// What the top bar says when an external control did something (SEG-116).
///
/// The title names the action or the target in the words its assignment
/// uses, so the player reads back what they assigned; the body is the value
/// it set, as its editor writes it. A control that set several
/// targets names the first and counts the rest.
({String title, String? body}) externalFeedbackText(
  AppLocalizations l10n,
  List<String> trackNames,
  LooperRepository looper,
  ExternalFeedback feedback,
) => switch (feedback) {
  ExternalActionDone(:final action, :final channels) => (
    title: _actionText(l10n, trackNames, action, channels),
    body: null,
  ),
  final ExternalControlsSet set => _controlsText(l10n, trackNames, looper, set),
};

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

({String title, String? body}) _controlsText(
  AppLocalizations l10n,
  List<String> trackNames,
  LooperRepository looper,
  ExternalControlsSet set,
) {
  final ({String title, String body}) first;
  if (set.powers.entries.firstOrNull case MapEntry(
    key: final target,
    :final value,
  )) {
    first = (
      title: _powerName(l10n, trackNames, looper, target),
      body: value ? l10n.externalConditionOn : l10n.externalConditionOff,
    );
  } else {
    final MapEntry(key: target, :value) = set.values.entries.first;
    first = (
      title: _valueName(l10n, trackNames, looper, target),
      body: controlValueReadout(l10n, target, value),
    );
  }
  final more = set.count - 1;
  return (
    title: first.title,
    body: more == 0
        ? first.body
        : '${first.body}  ${l10n.externalFeedbackMore(more)}',
  );
}

/// An effect, rack or chain, after the place it sits.
String _powerName(
  AppLocalizations l10n,
  List<String> trackNames,
  LooperRepository looper,
  FxBindingTarget target,
) => l10n.actionScoped(
  fxStageLabel(l10n, trackNames, target.address),
  expressionActivationName(l10n, looper, target),
);

/// A value, after the place it belongs to, as the Expression editor names it.
String _valueName(
  AppLocalizations l10n,
  List<String> trackNames,
  LooperRepository looper,
  ControlValueTarget target,
) {
  final place = expressionTargetName(
    l10n,
    trackNames,
    looper,
    target,
  ).destination;
  final row = expressionRowName(l10n, trackNames, looper, target);
  return row == place ? row : l10n.actionScoped(place, row);
}
