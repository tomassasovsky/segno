import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/external_feedback.dart';
import 'package:segno/control/view/external_feedback_text.dart';
import 'package:segno/l10n/l10n.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  final looper = _MockLooperRepository();
  const names = ['Drums', 'Bass'];
  const chain = FxChainTarget(FxAddress(stage: FxStage.track));

  ({String title, String? body}) text(ExternalFeedback feedback) =>
      externalFeedbackText(l10n, names, looper, feedback);

  group('externalFeedbackText (SEG-116)', () {
    test('an action reads as its assignment does', () {
      expect(
        text(
          const ExternalActionDone(CommandAction(ControlCommand.newLoop), []),
        ),
        (title: 'New session', body: null),
      );
    });

    test('a Selected-track action names the track it hit', () {
      expect(
        text(
          const ExternalActionDone(
            TrackOperationAction(
              operation: TrackOperation.mute,
              scope: SelectedTrackScope(),
            ),
            [1],
          ),
        ),
        (title: 'Bass · Mute', body: null),
      );
      expect(
        text(const ExternalActionDone(CommandAction(ControlCommand.undo), [1])),
        (title: 'Bass · Undo', body: null),
      );
    });

    test('an effect turned on names where it sits, then On', () {
      expect(text(ExternalControlsSet(powers: {chain: true})), (
        title: 'Drums · Every effect',
        body: 'On',
      ));
    });

    test('a value names its place and control, then the value', () {
      expect(
        text(ExternalControlsSet(values: {const TrackVolumeTarget(1): 0})),
        (title: 'Bass · Volume', body: '−∞'),
      );
    });

    test('several targets: the first, and how many more', () {
      expect(
        text(
          ExternalControlsSet(
            powers: {chain: false},
            values: {
              const TrackVolumeTarget(0): 0,
              const TrackVolumeTarget(1): 0,
            },
          ),
        ),
        (title: 'Drums · Every effect', body: 'Off  +2'),
      );
    });
  });
}
