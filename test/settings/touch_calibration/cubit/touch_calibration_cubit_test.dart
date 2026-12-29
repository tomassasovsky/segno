import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:screen_link_client/screen_link_client.dart';
import 'package:segno/settings/touch_calibration/cubit/touch_calibration_cubit.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';

import '../../../helpers/link_streams.dart';
import '../fake_touch_calibration_client.dart';

const _capture = <TouchPoint>[
  (x: 0.1, y: 0.1),
  (x: 0.9, y: 0.1),
  (x: 0.9, y: 0.9),
  (x: 0.1, y: 0.9),
  (x: 0.5, y: 0.5),
];
const ({int height, int width}) _panel = (width: 1024, height: 600);
const _test = <TouchPoint>[(x: 0.3, y: 0.3), (x: 0.7, y: 0.7)];

/// A Track display link that records the targets drawn on it, and answers
/// whether it is reachable.
class _Link extends NoopMainScreenLink with LinkStreams {
  bool linked = true;
  final shown = <({TouchPoint? target, String label})>[];

  @override
  Future<bool> showCalibrationTarget(
    TouchPoint? target, {
    String label = '',
  }) async {
    shown.add((target: target, label: label));
    return linked;
  }
}

/// Taps that land shifted right and down from where they were aimed.
const _skew = TouchMatrix(1, 0, 0.05, 0, 1, 0.03);

void main() {
  late FakeTouchCalibrationClient client;
  late GuardRegistry guards;

  /// The visible area in the settings.
  late VisibleArea kept;
  late bool failKeepArea;

  TouchCalibrationCubit cubit() => TouchCalibrationCubit(
    calibration: TouchCalibrationRepository(client: client),
    guards: guards,
    screen: TouchScreen.readout,
    panel: _panel,
    keptArea: kept,
    keepArea: (area) async {
      if (failKeepArea) throw StateError('read-only');
      kept = area;
    },
    putBackArea: (area) async => kept = area,
    captureTargets: _capture,
    testTargets: _test,
  );

  /// Starts [c] and taps every capture target the way [_skew] lands them.
  void capture(FakeAsync async, TouchCalibrationCubit c) {
    c.start();
    async.flushMicrotasks();
    c.areaSeen();
    for (final target in _capture) {
      c.tap(_skew.map(target));
    }
    async.flushMicrotasks();
  }

  /// Hits every test target.
  void passTest(TouchCalibrationCubit c) => _test.forEach(c.tap);

  setUp(() {
    client = FakeTouchCalibrationClient();
    guards = GuardRegistry();
    kept = kWholePanel;
    failKeepArea = false;
  });

  /// The calibration guards held right now.
  List<ActiveOperation> calibrating() => [
    for (final op in guards.active)
      if (op.kind == GuardKind.touchCalibration) op,
  ];

  group('calibration guard', () {
    test('is held from the first target', () {
      fakeAsync((async) {
        final c = cubit()..start();
        async.flushMicrotasks();
        c.areaSeen();
        expect(c.state.phase, TouchCalibrationPhase.capture);
        expect(calibrating(), hasLength(1));
        expect(
          guards.blockers(
            GuardKind.touchCalibration,
            const GuardScope.internal(),
          ),
          isNotEmpty,
        );
      });
    });

    test('is held through the test and a Restart', () {
      fakeAsync((async) {
        final c = cubit();
        capture(async, c);
        expect(c.state.phase, TouchCalibrationPhase.test);
        expect(calibrating(), hasLength(1));
        c.restart();
        async.flushMicrotasks();
        expect(c.state.phase, TouchCalibrationPhase.capture);
        expect(calibrating(), hasLength(1));
      });
    });

    test('is released once Keep has stored the calibration', () {
      fakeAsync((async) {
        client.writeGate = Completer<void>();
        final c = cubit();
        capture(async, c);
        passTest(c);
        c.keep();
        async.flushMicrotasks();
        expect(c.state.phase, TouchCalibrationPhase.saving);
        expect(calibrating(), hasLength(1));
        client.writeGate!.complete();
        async.flushMicrotasks();
        expect(c.state.phase, TouchCalibrationPhase.kept);
        expect(calibrating(), isEmpty);
      });
    });

    test('is released once Cancel has reverted', () {
      fakeAsync((async) {
        final c = cubit();
        capture(async, c);
        c.cancel();
        async.flushMicrotasks();
        expect(c.state.phase, TouchCalibrationPhase.reverted);
        expect(c.state.timedOut, isFalse);
        expect(client.calls.last, 'restore readout');
        expect(calibrating(), isEmpty);
      });
    });

    test('is released once the countdown has reverted', () {
      fakeAsync((async) {
        final c = cubit();
        capture(async, c);
        async.elapse(const Duration(seconds: 30));
        expect(c.state.phase, TouchCalibrationPhase.reverted);
        expect(calibrating(), isEmpty);
      });
    });

    test('is held through a failure until leaving', () {
      fakeAsync((async) {
        client.failApply = true;
        final c = cubit();
        capture(async, c);
        expect(c.state.phase, TouchCalibrationPhase.failed);
        expect(calibrating(), hasLength(1));
        _close(async, c);
        expect(calibrating(), isEmpty);
      });
    });

    test('is released after leaving has reverted', () {
      fakeAsync((async) {
        client.restoreGate = Completer<void>();
        final c = cubit();
        capture(async, c);
        _close(async, c);
        expect(calibrating(), hasLength(1));
        client.restoreGate!.complete();
        async.flushMicrotasks();
        expect(calibrating(), isEmpty);
      });
    });

    test('a failed read releases it: nothing was applied', () {
      fakeAsync((async) {
        client.failRead = true;
        final c = cubit()..start();
        async.flushMicrotasks();
        c.areaSeen();
        expect(c.state.phase, TouchCalibrationPhase.failed);
        expect(calibrating(), isEmpty);
      });
    });

    test('Cancel while reading ends the session: no target follows', () {
      fakeAsync((async) {
        client.readGate = Completer<void>();
        final c = cubit()..start();
        async.flushMicrotasks();
        c.areaSeen();
        expect(c.state.phase, TouchCalibrationPhase.loading);
        c.cancel();
        async.flushMicrotasks();
        expect(c.state.phase, TouchCalibrationPhase.reverted);
        expect(calibrating(), isEmpty);
        client.readGate!.complete();
        async.flushMicrotasks();
        expect(c.state.phase, TouchCalibrationPhase.reverted);
        expect(c.state.target, isNull);
      });
    });

    test('leaving during a Cancel holds it until that revert lands', () {
      fakeAsync((async) {
        final c = cubit();
        capture(async, c);
        client.restoreGate = Completer<void>();
        c.cancel();
        async.flushMicrotasks();
        _close(async, c);
        expect(client.inForce, isNotNull);
        expect(calibrating(), hasLength(1));
        client.restoreGate!.complete();
        async.flushMicrotasks();
        expect(client.inForce, isNull);
        expect(calibrating(), isEmpty);
      });
    });

    test('leaving during a Cancel whose revert fails retries it before '
        'releasing', () {
      fakeAsync((async) {
        final c = cubit();
        capture(async, c);
        final gate = client.restoreGate = Completer<void>();
        c.cancel();
        async.flushMicrotasks();
        _close(async, c);
        client.restoreGate = null;
        gate.completeError(StateError('udev is wedged'));
        async.flushMicrotasks();
        expect(
          client.calls.where((call) => call == 'restore readout'),
          hasLength(2),
        );
        expect(client.inForce, isNull);
        expect(calibrating(), isEmpty);
      });
    });

    test('refuses to start under another touch calibration, and says why', () {
      fakeAsync((async) {
        final other = guards.enter(
          GuardKind.touchCalibration,
          const GuardScope.internal(),
          purpose: 'touch calibration',
        );
        final c = cubit()..start();
        async.flushMicrotasks();
        c.areaSeen();
        expect(
          c.state,
          const TouchCalibrationState(
            phase: .refused,
            busyKind: GuardKind.touchCalibration,
          ),
        );
        expect(client.calls, isEmpty);
        c.tap(_capture.first);
        expect(c.state.phase, TouchCalibrationPhase.refused);
        c.cancel();
        async.flushMicrotasks();
        expect(c.state.phase, TouchCalibrationPhase.reverted);
        expect(client.calls, isEmpty);
        other.release();
        expect(guards.active, isEmpty);
      });
    });

    test('refuses to start during a shutdown', () {
      fakeAsync((async) {
        guards.enter(
          GuardKind.restart,
          const GuardScope.internal(),
          purpose: 'power off',
        );
        final c = cubit()..start();
        async.flushMicrotasks();
        c.areaSeen();
        expect(c.state.phase, TouchCalibrationPhase.refused);
        expect(c.state.busyKind, GuardKind.restart);
      });
    });

    for (final audio in [
      GuardKind.capture,
      GuardKind.sessionApply,
      GuardKind.deviceChange,
      GuardKind.calibration,
    ]) {
      test('starts while a ${audio.name} runs, and refuses none later', () {
        fakeAsync((async) {
          guards.enter(audio, const GuardScope.internal(), purpose: 'audio');
          final c = cubit()..start();
          async.flushMicrotasks();
          c.areaSeen();
          expect(c.state.phase, TouchCalibrationPhase.capture);
          expect(calibrating(), hasLength(1));
          expect(
            guards.blockers(audio, const GuardScope.internal()),
            everyElement(
              isA<ActiveOperation>().having(
                (op) => op.kind,
                'kind',
                isNot(GuardKind.touchCalibration),
              ),
            ),
          );
        });
      });
    }
  });

  test('walks the capture targets in order', () {
    fakeAsync((async) {
      final c = cubit()..start();
      async.flushMicrotasks();
      c.areaSeen();
      expect(
        c.state,
        const TouchCalibrationState(
          phase: .capture,
          steps: 5,
          target: (x: 0.1, y: 0.1),
          targets: _capture,
        ),
      );
      c.tap((x: 0.1, y: 0.1));
      expect(c.state.step, 1);
      expect(c.state.target, _capture[1]);
    });
  });

  test('applies the fit, so the skewed taps land where they were aimed', () {
    fakeAsync((async) {
      final c = cubit();
      capture(async, c);
      expect(client.calls, ['read readout', 'apply readout']);
      for (final target in _capture) {
        final back = client.inForce!.map(_skew.map(target));
        expect(back.x, closeTo(target.x, 1e-9));
        expect(back.y, closeTo(target.y, 1e-9));
      }
      expect(
        c.state,
        const TouchCalibrationState(
          phase: .test,
          steps: 2,
          target: (x: 0.3, y: 0.3),
          secondsLeft: 30,
          targets: _capture,
        ),
      );
    });
  });

  test('stores nothing until Keep, so a power cycle drops an untried fit', () {
    fakeAsync((async) {
      const previous = TouchMatrix(1.1, 0, -0.02, 0, 0.9, 0.04);
      client.stored = client.inForce = previous;
      final c = cubit();
      capture(async, c);
      expect(client.inForce, isNot(previous));
      expect(client.stored, previous);
    });
  });

  test('composes the fit with the calibration already in force', () {
    fakeAsync((async) {
      const previous = TouchMatrix(1.1, 0, -0.02, 0, 0.9, 0.04);
      client.stored = previous;
      final c = cubit();
      capture(async, c);
      final fit = fitTouchMatrix([
        for (final t in _capture) _skew.map(t),
      ], _capture)!;
      expect(client.inForce, fit.after(previous));
    });
  });

  test('taps on a line cannot fix a matrix, so the capture starts over', () {
    fakeAsync((async) {
      final c = cubit()..start();
      async.flushMicrotasks();
      c.areaSeen();
      for (var i = 0; i < _capture.length; i++) {
        c.tap((x: 0.1 * i, y: 0.1 * i));
      }
      async.flushMicrotasks();
      expect(client.calls, ['read readout']);
      expect(c.state.phase, TouchCalibrationPhase.capture);
      expect(c.state.step, 0);
      expect(c.state.fitFailed, isTrue);
      // Told until the new round starts.
      c.tap(_capture.first);
      expect(c.state.step, 1);
      expect(c.state.fitFailed, isFalse);
    });
  });

  test('Keep does nothing until every test target has been hit', () {
    fakeAsync((async) {
      final c = cubit();
      capture(async, c);
      for (final target in _test) {
        expect(c.state.canKeep, isFalse);
        c.keep();
        async.flushMicrotasks();
        expect(c.state.phase, TouchCalibrationPhase.test);
        c.tap(target);
      }
      expect(client.calls, isNot(contains('write readout')));
      expect(c.state.canKeep, isTrue);
      c.keep();
      async.flushMicrotasks();
      expect(c.state.phase, TouchCalibrationPhase.kept);
    });
  });

  test('without test targets, Keep stores it at once', () {
    fakeAsync((async) {
      final c = TouchCalibrationCubit(
        calibration: TouchCalibrationRepository(client: client),
        guards: guards,
        screen: TouchScreen.main,
        panel: _panel,
        keptArea: kept,
        keepArea: (area) async => kept = area,
        putBackArea: (area) async => kept = area,
        captureTargets: _capture,
        testTargets: const [],
      );
      capture(async, c);
      expect(c.state.canKeep, isTrue);
      c.keep();
      async.flushMicrotasks();
      expect(c.state.phase, TouchCalibrationPhase.kept);
    });
  });

  test('a test tap counts only near its target', () {
    fakeAsync((async) {
      final c = cubit();
      capture(async, c);
      c.tap((x: 0.5, y: 0.5));
      expect(c.state.step, 0);
      expect(c.state.missed, isTrue);
      // The countdown runs on without dropping the message.
      async.elapse(const Duration(seconds: 1));
      expect(c.state.secondsLeft, 29);
      expect(c.state.missed, isTrue);
      c.tap((x: 0.31, y: 0.29));
      expect(c.state.step, 1);
      expect(c.state.missed, isFalse);
      expect(c.state.target, _test[1]);
      c.tap((x: 0.7, y: 0.7));
      expect(c.state.target, isNull);
      expect(c.state.phase, TouchCalibrationPhase.test);
    });
  });

  test('the countdown reverts an untried calibration', () {
    fakeAsync((async) {
      final c = cubit();
      capture(async, c);
      async.elapse(const Duration(seconds: 10));
      expect(c.state.secondsLeft, 20);
      async.elapse(const Duration(seconds: 20));
      expect(c.state.phase, TouchCalibrationPhase.reverted);
      expect(c.state.timedOut, isTrue);
      expect(client.calls.last, 'restore readout');
      expect(client.inForce, isNull);
    });
  });

  test('the countdown puts a previous calibration back', () {
    fakeAsync((async) {
      const previous = TouchMatrix(1.1, 0, -0.02, 0, 0.9, 0.04);
      client.stored = client.inForce = previous;
      final c = cubit();
      capture(async, c);
      async.elapse(const Duration(seconds: 30));
      expect(c.state.phase, TouchCalibrationPhase.reverted);
      expect(client.inForce, previous);
    });
  });

  test('Keep stores the new calibration and stops the countdown', () {
    fakeAsync((async) {
      final c = cubit();
      capture(async, c);
      final applied = client.inForce;
      passTest(c);
      c.keep();
      expect(c.state.phase, TouchCalibrationPhase.saving);
      async.elapse(const Duration(seconds: 60));
      expect(c.state.phase, TouchCalibrationPhase.kept);
      expect(client.stored, applied);
      _close(async, c);
      expect(client.calls.last, 'write readout');
      expect(client.inForce, applied);
    });
  });

  test('Restart reverts, then captures again', () {
    fakeAsync((async) {
      final c = cubit();
      capture(async, c);
      c.restart();
      async.flushMicrotasks();
      expect(client.calls.last, 'restore readout');
      expect(c.state.phase, TouchCalibrationPhase.capture);
      expect(c.state.step, 0);
      async.elapse(const Duration(seconds: 60));
      expect(c.state.phase, TouchCalibrationPhase.capture);
    });
  });

  test('Cancel before anything was applied changes nothing', () {
    fakeAsync((async) {
      final c = cubit()..start();
      async.flushMicrotasks();
      c
        ..areaSeen()
        ..cancel();
      async.flushMicrotasks();
      expect(c.state.phase, TouchCalibrationPhase.reverted);
      expect(client.calls, ['read readout']);
    });
  });

  test('closing mid-test reverts', () {
    fakeAsync((async) {
      final c = cubit();
      capture(async, c);
      _close(async, c);
      expect(client.calls.last, 'restore readout');
    });
  });

  test('Cancel while the fit is applied reverts it once it lands', () {
    fakeAsync((async) {
      client.applyGate = Completer<void>();
      final c = cubit();
      capture(async, c);
      expect(c.state.phase, TouchCalibrationPhase.applying);
      c.cancel();
      async.flushMicrotasks();
      expect(client.calls.last, 'apply readout');
      client.applyGate!.complete();
      async.flushMicrotasks();
      expect(client.calls.last, 'restore readout');
      expect(client.inForce, isNull);
      expect(c.state.phase, TouchCalibrationPhase.reverted);
    });
  });

  test('leaving while the fit is applied reverts it once it lands', () {
    fakeAsync((async) {
      client.applyGate = Completer<void>();
      final c = cubit();
      capture(async, c);
      _close(async, c);
      client.applyGate!.complete();
      async.flushMicrotasks();
      expect(client.calls, [
        'read readout',
        'apply readout',
        'restore readout',
      ]);
      expect(client.inForce, isNull);
      // No countdown outlives the cubit to emit after it closed.
      async.elapse(const Duration(seconds: 60));
      expect(async.periodicTimerCount, 0);
    });
  });

  test('Keep and test taps do nothing while a revert runs', () {
    fakeAsync((async) {
      final c = cubit();
      capture(async, c);
      c
        ..restart()
        ..keep()
        ..tap(_test.first);
      expect(c.state.phase, TouchCalibrationPhase.reverting);
      async.flushMicrotasks();
      expect(client.calls, isNot(contains('write readout')));
      expect(client.stored, isNull);
    });
  });

  test('a failed apply says so, and leaving still reverts', () {
    fakeAsync((async) {
      client.failApply = true;
      final c = cubit();
      capture(async, c);
      expect(c.state.phase, TouchCalibrationPhase.failed);
      _close(async, c);
      expect(client.calls.last, 'restore readout');
    });
  });

  test('a failed Keep says so', () {
    fakeAsync((async) {
      client.failWrite = true;
      final c = cubit();
      capture(async, c);
      passTest(c);
      c.keep();
      async.flushMicrotasks();
      expect(c.state.phase, TouchCalibrationPhase.failed);
    });
  });

  final failures =
      <
        TouchCalibrationFailure,
        (
          void Function({required bool fail}),
          void Function(TouchCalibrationCubit c),
        )
      >{
        .apply: (({required fail}) => client.failApply = fail, (_) {}),
        .save: (({required fail}) => client.failWrite = fail, (c) => c.keep()),
        .undo: (
          ({required fail}) => client.failRestore = fail,
          (c) => c.cancel(),
        ),
      };
  for (final MapEntry(key: failure, value: (arrange, end))
      in failures.entries) {
    test('a failed ${failure.name} is named, and Start over undoes it and '
        'captures again', () {
      fakeAsync((async) {
        arrange(fail: true);
        final c = cubit();
        capture(async, c);
        passTest(c);
        end(c);
        async.flushMicrotasks();
        expect(c.state.phase, TouchCalibrationPhase.failed);
        expect(c.state.failure, failure);

        arrange(fail: false);
        c.restart();
        // Still told while the old calibration is put back.
        expect(c.state.phase, TouchCalibrationPhase.reverting);
        expect(c.state.failure, failure);
        async.flushMicrotasks();
        expect(client.inForce, isNull);
        expect(c.state.phase, TouchCalibrationPhase.capture);
        expect(c.state.failure, isNull);
        expect(calibrating(), hasLength(1));
      });
    });
  }

  test('Start over after a failed save measures from the calibration that '
      'save left behind', () {
    fakeAsync((async) {
      client.failWrite = true;
      final c = cubit();
      capture(async, c);
      passTest(c);
      c.keep();
      async.flushMicrotasks();
      // The helper stored it before it failed.
      client
        ..stored = _skew
        ..failWrite = false;
      c.restart();
      async.flushMicrotasks();
      expect(client.inForce, _skew);

      // Dead-on taps through the matrix in force leave it as it is.
      _capture.forEach(c.tap);
      async.flushMicrotasks();
      final tried = client.inForce!;
      expect(tried.c, closeTo(_skew.c, 1e-6));
      expect(tried.f, closeTo(_skew.f, 1e-6));
    });
  });

  test('a failed read is named, and Start over reads again', () {
    fakeAsync((async) {
      client.failRead = true;
      final c = cubit()..start();
      async.flushMicrotasks();
      expect(c.state.failure, TouchCalibrationFailure.read);

      client.failRead = false;
      c.restart();
      async.flushMicrotasks();
      expect(c.state.phase, TouchCalibrationPhase.area);
      expect(c.state.failure, isNull);
      expect(calibrating(), hasLength(1));
    });
  });

  test('a failed revert is tried again on leaving', () {
    fakeAsync((async) {
      client.failRestore = true;
      final c = cubit();
      capture(async, c);
      c.cancel();
      async.flushMicrotasks();
      expect(c.state.phase, TouchCalibrationPhase.failed);
      client.failRestore = false;
      _close(async, c);
      expect(client.calls.last, 'restore readout');
      expect(client.inForce, isNull);
    });
  });
  group('visible area', () {
    const area = (left: 14, top: 10, right: 18, bottom: 12);

    /// Starts [c], moves the sides to [area] and taps every target where it
    /// is drawn.
    void captureInside(FakeAsync async, TouchCalibrationCubit c) {
      c.start();
      async.flushMicrotasks();
      c
        ..setArea(area)
        ..areaSeen();
      while (c.state.phase == TouchCalibrationPhase.capture) {
        c.tap(c.state.target!);
      }
      async.flushMicrotasks();
    }

    /// Hits every test target where it is drawn.
    void passInside(TouchCalibrationCubit c) {
      while (c.state.target != null) {
        c.tap(c.state.target!);
      }
    }

    test('comes first, from the area last kept', () {
      fakeAsync((async) {
        kept = area;
        final c = cubit()..start();
        async.flushMicrotasks();
        expect(
          c.state,
          const TouchCalibrationState(
            phase: TouchCalibrationPhase.area,
            area: area,
          ),
        );
      });
    });

    test('a side stops at the furthest it can go', () {
      fakeAsync((async) {
        final c = cubit()..start();
        async.flushMicrotasks();
        c.setArea((left: -1, top: 999, right: 0, bottom: 0));
        expect(c.state.area, (
          left: 0,
          top: kMaxVisibleAreaInset,
          right: 0,
          bottom: 0,
        ));
      });
    });

    test('puts every target inside it, in the panel coordinates the matrix '
        'maps onto, so true taps change nothing', () {
      fakeAsync((async) {
        final c = cubit();
        captureInside(async, c);
        for (final target in c.state.targets) {
          expect(target.x * _panel.width, inInclusiveRange(14, 1024 - 18));
          expect(target.y * _panel.height, inInclusiveRange(10, 600 - 12));
        }
        expect(c.state.targets, isNot(_capture));
        final matrix = client.inForce!;
        for (final corner in const [(x: 0.0, y: 0.0), (x: 1.0, y: 1.0)]) {
          expect(matrix.map(corner).x, closeTo(corner.x, 1e-9));
          expect(matrix.map(corner).y, closeTo(corner.y, 1e-9));
        }
      });
    });

    test('is stored by Keep and by nothing before it', () {
      fakeAsync((async) {
        final c = cubit();
        captureInside(async, c);
        expect(c.state.phase, TouchCalibrationPhase.test);
        expect(kept, kWholePanel);
        passInside(c);
        c.keep();
        async.flushMicrotasks();
        expect(c.state.phase, TouchCalibrationPhase.kept);
        expect(kept, area);
      });
    });

    test('no answer, Cancel and leaving keep the old one', () {
      for (final end in <void Function(FakeAsync, TouchCalibrationCubit)>[
        (async, _) => async.elapse(const Duration(seconds: 30)),
        (_, c) => c.cancel(),
        _close,
      ]) {
        fakeAsync((async) {
          final c = cubit();
          captureInside(async, c);
          end(async, c);
          async.flushMicrotasks();
          expect(kept, kWholePanel);
          expect(client.inForce, isNull);
          expect(guards.active, isEmpty);
        });
      }
    });

    test('a touch calibration that cannot be stored puts the old one '
        'back', () {
      fakeAsync((async) {
        client.failWrite = true;
        final c = cubit();
        captureInside(async, c);
        passInside(c);
        c.keep();
        async.flushMicrotasks();
        expect(c.state.phase, TouchCalibrationPhase.failed);
        expect(kept, kWholePanel);
      });
    });

    // The drive filled up between the two.
    test('the old one comes back when nothing can be saved any more', () {
      fakeAsync((async) {
        client.failWrite = true;
        final c = cubit();
        captureInside(async, c);
        passInside(c);
        c.keep();
        failKeepArea = true;
        async.flushMicrotasks();
        expect(c.state.phase, TouchCalibrationPhase.failed);
        expect(kept, kWholePanel);
      });
    });

    test('one that cannot be saved stores no touch calibration', () {
      fakeAsync((async) {
        failKeepArea = true;
        final c = cubit();
        captureInside(async, c);
        passInside(c);
        c.keep();
        async.flushMicrotasks();
        expect(c.state.phase, TouchCalibrationPhase.failed);
        expect(client.stored, isNull);
      });
    });
  });

  group('the Track display', () {
    late _Link link;

    setUp(() => link = _Link());

    TouchCalibrationCubit onTrackDisplay() => TouchCalibrationCubit(
      calibration: TouchCalibrationRepository(client: client),
      guards: guards,
      screen: TouchScreen.readout,
      panel: _panel,
      keptArea: kept,
      keepArea: (area) async => kept = area,
      putBackArea: (area) async => kept = area,
      captureTargets: _capture,
      testTargets: _test,
      readout: ReadoutRepository(link: link),
    );

    blocTest<TouchCalibrationCubit, TouchCalibrationState>(
      'a tap there reaches the calibration',
      build: onTrackDisplay,
      act: (c) async {
        c.start();
        await pumpEventQueue();
        link.answers.add(true);
        link.taps.add(_capture.first);
      },
      skip: 2,
      expect: () => [
        TouchCalibrationState(
          phase: TouchCalibrationPhase.capture,
          step: 1,
          steps: _capture.length,
          target: _capture[1],
          targets: _capture,
        ),
      ],
    );

    blocTest<TouchCalibrationCubit, TouchCalibrationState>(
      'mirrors the target and its label there',
      build: onTrackDisplay,
      act: (c) async {
        c.mirror(_capture.first, label: '1 of 5');
        await pumpEventQueue();
      },
      expect: () => <TouchCalibrationState>[],
      verify: (_) => expect(link.shown, [
        (target: _capture.first, label: '1 of 5'),
        // And clears it when the calibration closes.
        (target: null, label: ''),
      ]),
    );

    blocTest<TouchCalibrationCubit, TouchCalibrationState>(
      'a Track display that cannot be reached ends the calibration',
      build: onTrackDisplay,
      act: (c) async {
        c.start();
        await pumpEventQueue();
        link.linked = false;
        c.mirror(_capture.first, label: '1 of 5');
        await pumpEventQueue();
      },
      verify: (c) => expect(c.state.phase, TouchCalibrationPhase.reverted),
    );

    test('its arrows move the area, its answers lead on or cancel', () async {
      final c = onTrackDisplay()..start();
      await pumpEventQueue();
      link.areas.add((left: 3, top: 0, right: 0, bottom: 0));
      expect(c.state.area.left, 3);
      link.answers.add(true);
      expect(c.state.phase, TouchCalibrationPhase.capture);
      // A late Cancel from the step that is gone is not for this one.
      link.answers.add(false);
      expect(c.state.phase, TouchCalibrationPhase.capture);
      await c.close();

      final other = onTrackDisplay()..start();
      await pumpEventQueue();
      link.answers.add(false);
      await pumpEventQueue();
      expect(other.state.phase, TouchCalibrationPhase.reverted);
      await other.close();
    });

    test('close clears the target there and stops taking its taps', () async {
      final c = onTrackDisplay();
      expect(link.taps.hasListener, isTrue);
      await c.close();
      expect(link.taps.hasListener, isFalse);
      expect(link.shown.last, (target: null, label: ''));
    });

    test('the main display draws nothing on the Track display', () async {
      final c = cubit()..mirror(_capture.first, label: '1 of 5');
      await pumpEventQueue();
      await c.close();
      expect(link.shown, isEmpty);
      expect(link.taps.hasListener, isFalse);
    });
  });
}

void _close(FakeAsync async, TouchCalibrationCubit c) {
  c.close().ignore();
  async.flushMicrotasks();
}
