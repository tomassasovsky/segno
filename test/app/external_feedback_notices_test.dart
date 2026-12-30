import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/external_feedback_notices.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/external_feedback.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/notices.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/notice_log.dart';

ExternalFeedback _volume(double value) =>
    ExternalFeedback(values: {const TrackVolumeTarget(0): value});

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  void run(
    void Function(
      FakeAsync clock,
      StreamController<ExternalFeedback> feedback,
      NoticesCubit notices,
      NoticeLog log,
    )
    body,
  ) {
    fakeAsync((clock) {
      final feedback = StreamController<ExternalFeedback>();
      final notices = NoticesCubit();
      final log = NoticeLog(notices);
      final presenter = ExternalFeedbackNotices(
        feedback: feedback.stream,
        notices: notices,
        trackNames: () => const ['Drums'],
        rig: () => const ControlRig(),
        fadeUnit: () => FadeUnit.loops,
      );
      body(clock, feedback, notices, log);
      unawaited(presenter.close());
      unawaited(feedback.close());
      unawaited(notices.close());
      clock.flushMicrotasks();
    });
  }

  group('ExternalFeedbackNotices (SEG-116)', () {
    test('a press is a brief confirmation in the top bar', () {
      run((clock, feedback, notices, log) {
        feedback.add(
          ExternalFeedback(
            actions: const [
              ExternalActionResult(CommandAction(ControlCommand.newLoop), []),
            ],
          ),
        );
        clock.flushMicrotasks();
        final notice = notices.state.message!.notice;
        expect(notice.id, AppNoticeId.externalControl);
        expect(notice.tone, NoticeTone.success);
        expect(notice.duration, const Duration(seconds: 4));
        expect(notice.settle, const Duration(milliseconds: 500));
        expect(notice.title(l10n), 'New session');
        expect(notice.body, isNull);
        clock.elapse(const Duration(milliseconds: 4499));
        expect(notices.state.message, isNotNull);
        clock.elapse(const Duration(milliseconds: 1));
        expect(notices.state.message, isNull);
      });
    });

    for (final command in [
      ControlCommand.instrumentNext,
      ControlCommand.instrumentPrevious,
    ]) {
      ExternalFeedback press({
        Map<ControlValueTarget, double> values = const {},
      }) => ExternalFeedback(
        actions: [ExternalActionResult(CommandAction(command), const [])],
        values: values,
      );

      test('a press of ${command.name} has an id of its own, for the stage to '
          'leave out', () {
        run((clock, feedback, notices, _) {
          feedback.add(press());
          clock.flushMicrotasks();
          expect(
            notices.state.message!.notice.id,
            AppNoticeId.externalInstrument,
          );
        });
      });

      test('a press of ${command.name} that also changed two values is said '
          'on the stage', () {
        run((clock, feedback, notices, _) {
          feedback.add(
            press(
              values: {
                const TrackVolumeTarget(0): 0.5,
                const TrackPanTarget(0): 0.25,
              },
            ),
          );
          clock.flushMicrotasks();
          expect(notices.state.message!.notice.id, AppNoticeId.externalControl);
        });
      });
    }

    test('a multi-target press says the action and a row per target, each '
        'with its track', () {
      run((clock, feedback, notices, _) {
        feedback.add(
          ExternalFeedback(
            actions: const [
              ExternalActionResult(CommandAction(ControlCommand.newLoop), []),
            ],
            powers: {
              const FxChainTarget(FxAddress(stage: FxStage.track)): true,
            },
            values: {
              const TrackVolumeTarget(0): 0.5,
              const TrackPanTarget(0): 0.25,
              const TrackPanTarget(1): 0.75,
            },
          ),
        );
        clock.flushMicrotasks();
        final notice = notices.state.message!.notice;
        expect(notice.title(l10n), 'New session · 4 targets changed');
        expect(notice.body, isNull);
        expect(notice.detailRows, hasLength(4));
        expect(notice.detailRows!.map((row) => row.channel), [0, 0, 0, 1]);
      });
    });

    test('a moving pedal changes the message at most once an interval and '
        'ends on the newest value', () {
      run((clock, feedback, notices, log) {
        for (final value in <double>[0.1, 0.2, 0.3, 0]) {
          feedback.add(_volume(value));
          clock
            ..flushMicrotasks()
            ..elapse(const Duration(milliseconds: 20));
        }
        expect(log.shown, hasLength(1));
        clock.elapse(const Duration(milliseconds: 100));
        expect(log.shown, hasLength(2));
        expect(notices.state.message!.notice.body!(l10n), '−∞');
        // The flush that shows the last value lands 80 ms before here, so
        // the stay has that much already gone.
        clock.elapse(const Duration(milliseconds: 4400));
        expect(notices.state.message, isNotNull);
        clock.elapse(const Duration(milliseconds: 100));
        expect(notices.state.message, isNull);
      });
    });

    test('a press while a pedal moves is said at once, and the older value '
        'is not said after it', () {
      run((clock, feedback, notices, log) {
        feedback.add(_volume(0.5));
        clock.flushMicrotasks();
        feedback.add(_volume(0));
        clock.flushMicrotasks();
        feedback.add(
          ExternalFeedback(
            actions: const [
              ExternalActionResult(CommandAction(ControlCommand.newLoop), []),
            ],
          ),
        );
        clock
          ..flushMicrotasks()
          ..elapse(const Duration(milliseconds: 200));
        expect(
          [for (final notice in log.shown) notice.title(l10n)],
          ['Drums · Volume', 'New session'],
        );
      });
    });
  });
}
