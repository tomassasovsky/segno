import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/external_feedback.dart';
import 'package:segno/control/view/external_feedback_text.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:settings_repository/settings_repository.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  const rig = ControlRig();
  const names = ['Drums', 'Bass'];
  const chain = FxChainTarget(FxAddress(stage: FxStage.track));

  ({String title, String? body, List<ExternalFeedbackRow> rows}) text(
    ExternalFeedback feedback,
  ) => externalFeedbackText(
    l10n,
    names,
    rig,
    feedback,
    fadeUnit: FadeUnit.loops,
  );

  group('externalFeedbackText (SEG-116)', () {
    test('an action reads as its assignment does', () {
      expect(
        text(
          ExternalFeedback(
            actions: const [
              ExternalActionResult(CommandAction(ControlCommand.newLoop), []),
            ],
          ),
        ),
        (title: 'New session', body: null, rows: const <ExternalFeedbackRow>[]),
      );
    });

    test('a Selected-track action names the track it hit', () {
      expect(
        text(
          ExternalFeedback(
            actions: const [
              ExternalActionResult(
                TrackOperationAction(
                  operation: TrackOperation.mute,
                  scope: SelectedTrackScope(),
                ),
                [1],
              ),
            ],
          ),
        ),
        (title: 'Bass · Mute', body: null, rows: const <ExternalFeedbackRow>[]),
      );
      expect(
        text(
          ExternalFeedback(
            actions: const [
              ExternalActionResult(CommandAction(ControlCommand.undo), [1]),
            ],
          ),
        ),
        (title: 'Bass · Undo', body: null, rows: const <ExternalFeedbackRow>[]),
      );
    });

    test('an effect turned on names where it sits, then On', () {
      final result = text(ExternalFeedback(powers: {chain: true}));
      expect(result.title, 'Drums · Every effect');
      expect(result.body, 'On');
      expect(result.rows, [
        (
          label: 'Drums · Every effect',
          value: 'On',
          channel: 0,
          short: 'Every effect',
        ),
      ]);
    });

    test('a value names its place and control, then the value', () {
      final result = text(
        ExternalFeedback(values: {const TrackVolumeTarget(1): 0}),
      );
      expect(result.title, 'Bass · Volume');
      expect(result.body, '−∞');
      expect(result.rows, [
        (label: 'Bass · Volume', value: '−∞', channel: 1, short: 'Volume'),
      ]);
    });

    test('several targets have a heading and explicit rows', () {
      final result = text(
        ExternalFeedback(
          powers: {chain: false},
          values: {
            const TrackVolumeTarget(0): 0,
            const TrackVolumeTarget(1): 0,
          },
        ),
      );
      expect(result.title, '3 targets changed');
      expect(result.body, isNull);
      expect(result.rows, [
        (
          label: 'Drums · Every effect',
          value: 'Off',
          channel: 0,
          short: 'Every effect',
        ),
        (label: 'Drums · Volume', value: '−∞', channel: 0, short: 'Volume'),
        (label: 'Bass · Volume', value: '−∞', channel: 1, short: 'Volume'),
      ]);
    });

    test('one event combines its action and landed target changes', () {
      final result = text(
        ExternalFeedback(
          actions: const [
            ExternalActionResult(CommandAction(ControlCommand.newLoop), []),
          ],
          powers: {chain: true},
          values: {const TrackVolumeTarget(1): 0.5},
        ),
      );
      expect(result.title, 'New session · 2 targets changed');
      expect(result.body, isNull);
      expect(result.rows, [
        (
          label: 'Drums · Every effect',
          value: 'On',
          channel: 0,
          short: 'Every effect',
        ),
        (
          label: 'Bass · Volume',
          value: '−27.0 dB',
          channel: 1,
          short: 'Volume',
        ),
      ]);
    });
  });
}
