import 'dart:async';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:update_repository/update_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/open_power.dart';
import '../../helpers/test_log.dart';

/// The steps of a save with a session and no recording.
const List<PowerStep> sessionSteps = [
  PowerStep.stopPlayback,
  PowerStep.saveSettings,
  PowerStep.writeSession,
  PowerStep.finishOnDisk,
];

void main() {
  const named = PowerSnapshot(currentSessionName: 'set');
  const unnamed = PowerSnapshot(automaticName: 'New session 5');
  const empty = PowerSnapshot(sessionHasContent: false);
  const namedEmpty = PowerSnapshot(
    currentSessionName: 'set',
    sessionHasContent: false,
  );
  const inFlight = PowerSnapshot(takeInFlight: true, currentSessionName: 'set');
  const transfer = PowerSnapshot(
    transferInFlight: true,
    currentSessionName: 'set',
  );
  const update = PowerSnapshot(updateInFlight: true, currentSessionName: 'set');

  group(PowerCubit, () {
    late List<String> log;
    var now = DateTime(2026);

    /// Runs [body] on a clock the test moves through [now].
    Future<void> clocked(Future<void> Function() body) =>
        withClock(Clock(() => now), body);

    late GuardRegistry guards;

    setUp(() {
      log = <String>[];
      guards = GuardRegistry();
    });

    PowerCubit build({
      FutureOr<void> Function({required bool retry})? flush,
      Future<void> Function()? storageSettled,
      PowerStorage? storage,
      Future<void> Function()? powerOff,
      Future<void> Function()? reboot,
      Future<bool> Function()? updateInstalling,
      Duration markHold = Duration.zero,
      LogSink logSink = silentLog,
    }) {
      return PowerCubit(
        log: logSink,
        stopTransport: () => log.add('stop'),
        flush: flush ?? ({required retry}) => log.add('flush'),
        storage:
            storage ??
            PowerStorage(
              settled:
                  storageSettled ??
                  () async {
                    log.add('storage');
                  },
            ),
        guards: guards,
        pedalGoodbye: () => log.add('pedal'),
        pedalResume: () => log.add('pedal back'),
        powerOff:
            powerOff ??
            () async {
              log.add('powerOff');
            },
        reboot:
            reboot ??
            () async {
              log.add('reboot');
            },
        updateInstalling:
            updateInstalling ??
            () async {
              log.add('installer');
              return false;
            },
        markHold: markHold,
      );
    }

    Future<void> save() async => log.add('save');

    Future<void> failingSave() async {
      log.add('save');
      throw StateError('disk full');
    }

    group('press', () {
      blocTest<PowerCubit, PowerState>(
        'opens Power options whether or not anything is recorded',
        build: build,
        act: (cubit) => cubit.open(unnamed),
        expect: () => const [PowerState(phase: PowerPhase.options)],
      );

      blocTest<PowerCubit, PowerState>(
        'refuses during a take',
        build: build,
        act: (cubit) => cubit.press(inFlight),
        expect: () => const [
          PowerState(phase: PowerPhase.refuse, refusal: PowerRefusal.take),
        ],
      );

      blocTest<PowerCubit, PowerState>(
        'refuses during a transfer',
        build: build,
        act: (cubit) => cubit.press(transfer),
        expect: () => const [
          PowerState(phase: PowerPhase.refuse, refusal: PowerRefusal.transfer),
        ],
      );

      test(
        'refuses while a storage lease is held, read at each press',
        () async {
          final storage = PowerStorage(transfer: true);
          final cubit = build(storage: storage)..open(named);
          expect(
            cubit.state,
            const PowerState(
              phase: PowerPhase.refuse,
              refusal: PowerRefusal.transfer,
            ),
          );
          cubit.dismiss();
          storage.transfer = false;
          cubit.open(named);
          expect(cubit.state.phase, PowerPhase.options);
          // A lease taken while Power options are up refuses the commit.
          storage.transfer = true;
          cubit.shutDown(named, save: save);
          expect(cubit.state.refusal, PowerRefusal.transfer);
          expect(log, isEmpty);
          await cubit.close();
        },
      );

      blocTest<PowerCubit, PowerState>(
        'refuses during an update install',
        build: build,
        act: (cubit) => cubit.press(update),
        expect: () => const [
          PowerState(phase: PowerPhase.refuse, refusal: PowerRefusal.update),
        ],
      );

      blocTest<PowerCubit, PowerState>(
        'opens Power options once the install has ended or failed',
        build: build,
        act: (cubit) => cubit
          ..press(update)
          ..dismiss()
          ..open(named),
        expect: () => const [
          PowerState(phase: PowerPhase.refuse, refusal: PowerRefusal.update),
          PowerState(),
          PowerState(phase: PowerPhase.options),
        ],
      );

      blocTest<PowerCubit, PowerState>(
        'is ignored while the UI is up',
        build: build,
        seed: () => const PowerState(phase: PowerPhase.options),
        act: (cubit) => cubit.press(inFlight),
        expect: () => const <PowerState>[],
      );
    });

    blocTest<PowerCubit, PowerState>(
      'Cancel returns to idle and touches nothing',
      build: build,
      act: (cubit) => cubit
        ..open(named)
        ..dismiss(),
      expect: () => const [PowerState(phase: PowerPhase.options), PowerState()],
      verify: (_) => expect(log, isEmpty),
    );

    test('a save that wrote the session under another name: the goodbye says '
        'that one (SEG-138)', () async {
      final cubit = build()..open(named);
      cubit.shutDown(
        named,
        save: () async => cubit.sessionSavedAs('New session 5'),
      );
      await pumpEventQueue();
      expect(cubit.state.phase, PowerPhase.goodbye);
      expect(cubit.state.session, 'New session 5');
      await cubit.close();
    });

    test(
      'Restart: stop, flush, save, storage, then reboot exactly once',
      () async {
        final savedAt = DateTime(2026, 11, 2, 21, 47);
        final cubit = build();
        withClock(
          Clock.fixed(savedAt),
          () => cubit
            ..open(named)
            ..restart(named, save: save),
        );
        await pumpEventQueue();
        expect(log, [
          'stop',
          'flush',
          'save',
          'storage',
          'installer',
          'pedal',
          'reboot',
        ]);
        expect(
          cubit.state,
          PowerState(
            phase: PowerPhase.goodbye,
            action: PowerAction.restart,
            session: 'set',
            savedAt: savedAt,
          ),
        );
        await cubit.close();
      },
    );

    test('Shut down: the same order, then powerOff', () async {
      final cubit = build()
        ..open(named)
        ..shutDown(named, save: save);
      await pumpEventQueue();
      expect(log, [
        'stop',
        'flush',
        'save',
        'storage',
        'installer',
        'pedal',
        'powerOff',
      ]);
      expect(cubit.state.action, PowerAction.shutDown);
      await cubit.close();
    });

    test(
      'Restart from idle (Install and restart) runs the same path',
      () async {
        final cubit = build()..restart(named, save: save);
        await pumpEventQueue();
        expect(log, [
          'stop',
          'flush',
          'save',
          'storage',
          'installer',
          'pedal',
          'reboot',
        ]);
        await cubit.close();
      },
    );

    test('a named session saves even when it holds nothing', () async {
      final cubit = build()..restart(namedEmpty, save: save);
      await pumpEventQueue();
      expect(log, [
        'stop',
        'flush',
        'save',
        'storage',
        'installer',
        'pedal',
        'reboot',
      ]);
      await cubit.close();
    });

    test('Restart during a take is refused: no save, no reboot', () async {
      final cubit = build()..restart(inFlight, save: save);
      await pumpEventQueue();
      expect(
        cubit.state,
        const PowerState(phase: PowerPhase.refuse, refusal: PowerRefusal.take),
      );
      expect(log, isEmpty);
      await cubit.close();
    });

    test('Restart and Shut down during an update install are refused: no '
        'save, no reboot, no halt', () async {
      final cubit = build()..restart(update, save: save);
      await pumpEventQueue();
      expect(
        cubit.state,
        const PowerState(
          phase: PowerPhase.refuse,
          refusal: PowerRefusal.update,
        ),
      );
      cubit
        ..dismiss()
        ..open(named)
        ..shutDown(update, save: save);
      await pumpEventQueue();
      expect(cubit.state.refusal, PowerRefusal.update);
      expect(log, isEmpty);
      await cubit.close();
    });

    test('updateEnded turns only the update refusal into Power options, or '
        'into what still refuses', () async {
      final cubit = build()..updateEnded(named);
      expect(cubit.state.phase, PowerPhase.idle);

      cubit
        ..press(update)
        ..updateEnded(update);
      expect(cubit.state.refusal, PowerRefusal.update);
      cubit.updateEnded(named);
      expect(cubit.state, const PowerState(phase: PowerPhase.options));

      cubit
        ..dismiss()
        ..press(update)
        ..updateEnded(const PowerSnapshot(takeInFlight: true));
      expect(cubit.state.refusal, PowerRefusal.take);
      cubit.updateEnded(named);
      expect(cubit.state.refusal, PowerRefusal.take);
      expect(log, isEmpty);
      await cubit.close();
    });

    test('Restart and Shut down wait a moment after the refusal turned into '
        'Power options: the tap was for Keep playing', () {
      fakeAsync((async) {
        final cubit = build()
          ..press(update)
          ..updateEnded(named)
          ..shutDown(named, save: save);
        async.flushMicrotasks();
        expect(cubit.state.phase, PowerPhase.options);
        expect(log, isEmpty);

        async.elapse(PowerCubit.turnedHold);
        cubit.shutDown(named, save: save);
        async.flushMicrotasks();
        expect(log.last, 'powerOff');
        unawaited(cubit.close());
        async.flushMicrotasks();
      });
    });

    test('an install that ended lets the restart through: Install and '
        'restart reboots', () async {
      final cubit = build()..restart(update, save: save);
      await pumpEventQueue();
      cubit
        ..dismiss()
        ..restart(named, save: save);
      await pumpEventQueue();
      expect(log, [
        'stop',
        'flush',
        'save',
        'storage',
        'installer',
        'pedal',
        'reboot',
      ]);
      await cubit.close();
    });

    test('Retry waits for an update install too', () async {
      final cubit = build()..shutDown(named, save: failingSave);
      await pumpEventQueue();
      cubit.retry(update, save: save);
      await pumpEventQueue();
      expect(cubit.state.refusal, PowerRefusal.update);
      expect(log, ['stop', 'flush', 'save']);
      await cubit.close();
    });

    test('a take that started after the press refuses the commit', () async {
      final cubit = build()
        ..open(named)
        ..shutDown(inFlight, save: save);
      await pumpEventQueue();
      expect(cubit.state.phase, PowerPhase.refuse);
      expect(log, isEmpty);
      await cubit.close();
    });

    group('save steps', () {
      test('a named save reports each stage as it reaches it', () async {
        final flushed = Completer<void>();
        final written = Completer<void>();
        final settled = Completer<void>();
        final savedAt = DateTime(2026, 11, 2, 21, 47);
        final cubit = build(
          flush: ({required retry}) => flushed.future,
          storageSettled: () => settled.future,
        );
        withClock(
          Clock.fixed(savedAt),
          () => cubit
            ..open(named)
            ..shutDown(named, save: () => written.future),
        );
        expect(cubit.state.step, PowerStep.saveSettings);
        expect(cubit.state.session, 'set');
        expect(cubit.state.progress, 0.25);
        flushed.complete();
        await pumpEventQueue();
        expect(cubit.state.step, PowerStep.writeSession);
        expect(cubit.state.progress, 0.5);
        written.complete();
        await pumpEventQueue();
        expect(cubit.state.step, PowerStep.finishOnDisk);
        expect(cubit.state.progress, 0.75);
        settled.complete();
        await pumpEventQueue();
        expect(
          cubit.state,
          PowerState(
            phase: PowerPhase.goodbye,
            action: PowerAction.shutDown,
            session: 'set',
            savedAt: savedAt,
          ),
        );
        await cubit.close();
      });

      test('the steps run in order, each once', () async {
        final steps = <PowerStep>[];
        final cubit = build();
        final sub = cubit.stream.listen((state) {
          if (state.step case final step?) steps.add(step);
        });
        cubit
          ..open(named)
          ..restart(named, save: save);
        await pumpEventQueue();
        expect(steps, sessionSteps);
        await sub.cancel();
        await cubit.close();
      });

      test('an unnamed session saves under the automatic name, or under '
          'the name its save says it took', () async {
        for (final (written, shown) in [
          (null, 'New session 5'),
          ('New session 6', 'New session 6'),
        ]) {
          final cubit = build();
          cubit
            ..open(unnamed)
            ..shutDown(
              unnamed,
              save: () async {
                if (written != null) cubit.sessionSavedAs(written);
              },
            );
          expect(cubit.state.session, 'New session 5');
          expect(cubit.state.steps, sessionSteps);
          await pumpEventQueue();
          expect(cubit.state.phase, PowerPhase.goodbye);
          expect(cubit.state.session, shown);
          expect(cubit.state.savedAt, isNotNull);
          await cubit.close();
        }
      });

      test('Retry starts the steps over and keeps the session', () async {
        var fail = true;
        final steps = <PowerStep>[];
        final cubit = build();
        final sub = cubit.stream.listen((state) {
          if (state.step case final step?) steps.add(step);
        });
        cubit
          ..open(named)
          ..shutDown(
            named,
            save: () async {
              if (fail) throw StateError('disk full');
            },
          );
        await pumpEventQueue();
        expect(cubit.state.phase, PowerPhase.saveFailed);
        expect(cubit.state.step, isNull);
        expect(cubit.state.session, 'set');
        expect(steps, [
          PowerStep.stopPlayback,
          PowerStep.saveSettings,
          PowerStep.writeSession,
        ]);
        steps.clear();
        fail = false;
        cubit.retry(named, save: save);
        await pumpEventQueue();
        expect(steps, sessionSteps);
        expect(cubit.state.phase, PowerPhase.goodbye);
        await sub.cancel();
        await cubit.close();
      });

      test('Stay on forgets the session', () async {
        final cubit = build()
          ..open(named)
          ..shutDown(named, save: failingSave);
        await pumpEventQueue();
        cubit.dismiss();
        expect(cubit.state, const PowerState());
        await cubit.close();
      });
    });

    group('slow save (#1553)', () {
      test('a save under the threshold never shows its face', () {
        fakeAsync((async) {
          final states = <PowerState>[];
          final cubit = build();
          final sub = cubit.stream.listen(states.add);
          cubit
            ..open(named)
            ..shutDown(named, save: save);
          async.flushMicrotasks();
          expect(cubit.state.phase, PowerPhase.goodbye);
          expect(states.where((s) => s.slow), isEmpty);
          // The timer is gone: nothing marks the finished save slow later.
          async.elapse(PowerCubit.slowSave * 2);
          expect(states.where((s) => s.slow), isEmpty);
          unawaited(sub.cancel());
          unawaited(cubit.close());
          async.flushMicrotasks();
        });
      });

      test('a save past the threshold turns slow and stays slow', () {
        fakeAsync((async) {
          final written = Completer<void>();
          final cubit = build()
            ..open(named)
            ..shutDown(named, save: () => written.future);
          async.elapse(PowerCubit.slowSave - const Duration(milliseconds: 1));
          expect(cubit.state.step, PowerStep.writeSession);
          expect(cubit.state.slow, isFalse);
          async.elapse(const Duration(milliseconds: 1));
          expect(cubit.state.slow, isTrue);
          expect(cubit.state.step, PowerStep.writeSession);
          written.complete();
          async.flushMicrotasks();
          expect(cubit.state.phase, PowerPhase.goodbye);
          expect(cubit.state.slow, isFalse);
          unawaited(cubit.close());
          async.flushMicrotasks();
        });
      });

      test('a slow installer check after the save shows the Saving face', () {
        fakeAsync((async) {
          final asked = Completer<bool>();
          final cubit = build(updateInstalling: () => asked.future)
            ..open(named)
            ..shutDown(named, save: save);
          async.flushMicrotasks();
          expect(cubit.state.step, PowerStep.finishOnDisk);
          expect(cubit.state.slow, isFalse);
          async.elapse(PowerCubit.slowSave);
          expect(cubit.state.slow, isTrue);
          asked.complete(false);
          async.flushMicrotasks();
          expect(cubit.state.phase, PowerPhase.goodbye);
          unawaited(cubit.close());
          async.flushMicrotasks();
        });
      });

      test('a failed save leaves no timer to mark it slow', () {
        fakeAsync((async) {
          final cubit = build()
            ..open(named)
            ..shutDown(named, save: failingSave);
          async.flushMicrotasks();
          expect(cubit.state.phase, PowerPhase.saveFailed);
          async.elapse(PowerCubit.slowSave * 2);
          expect(cubit.state.phase, PowerPhase.saveFailed);
          expect(cubit.state.slow, isFalse);
          unawaited(cubit.close());
          async.flushMicrotasks();
        });
      });

      test('logs how long the save took', () async {
        final recorded = RecordingLog();
        final cubit = build(logSink: recorded.sink)
          ..open(named)
          ..shutDown(named, save: save);
        await pumpEventQueue();
        expect(cubit.state.phase, PowerPhase.goodbye);
        expect(
          recorded.lines,
          contains(matches(RegExp(r'^I power: saved in \d+ ms$'))),
        );
        await cubit.close();
      });
    });

    group('save failure', () {
      test('stays on: saveFailed, neither reboot nor powerOff', () async {
        final cubit = build()
          ..open(named)
          ..restart(named, save: failingSave);
        await pumpEventQueue();
        expect(
          cubit.state,
          const PowerState(
            phase: PowerPhase.saveFailed,
            action: PowerAction.restart,
            session: 'set',
          ),
        );
        expect(log, ['stop', 'flush', 'save']);
        expect(cubit.state.isDismissible, isTrue);
        await cubit.close();
      });

      test('a settings flush failure is a save failure too', () async {
        final cubit = build(
          flush: ({required retry}) => throw StateError('unconfirmed'),
        )..shutDown(named, save: save);
        await pumpEventQueue();
        expect(cubit.state.phase, PowerPhase.saveFailed);
        expect(log, ['stop']);
        await cubit.close();
      });

      test('Retry repeats the save with the repairing flush', () async {
        final attempts = <bool>[];
        var fail = true;
        final cubit = build(flush: ({required retry}) => attempts.add(retry))
          ..restart(
            named,
            save: () async {
              log.add('save');
              if (fail) throw StateError('disk full');
            },
          );
        await pumpEventQueue();
        expect(cubit.state.phase, PowerPhase.saveFailed);
        fail = false;
        cubit.retry(named, save: save);
        await pumpEventQueue();
        expect(attempts, [false, true]);
        expect(log, [
          'stop',
          'save',
          'stop',
          'save',
          'storage',
          'installer',
          'pedal',
          'reboot',
        ]);
        await cubit.close();
      });

      test('Retry still honours the take gate', () async {
        final cubit = build()..shutDown(named, save: failingSave);
        await pumpEventQueue();
        cubit.retry(inFlight, save: save);
        await pumpEventQueue();
        expect(
          cubit.state,
          const PowerState(
            phase: PowerPhase.refuse,
            refusal: PowerRefusal.take,
          ),
        );
        expect(log, ['stop', 'flush', 'save']);
        await cubit.close();
      });

      test('Stay on returns to idle; nothing halts', () async {
        final cubit = build()..shutDown(named, save: failingSave);
        await pumpEventQueue();
        cubit.dismiss();
        expect(cubit.state, const PowerState());
        cubit.retry(named, save: save);
        await pumpEventQueue();
        expect(log, ['stop', 'flush', 'save']);
        await cubit.close();
      });
    });

    group('unnamed session', () {
      test(
        'with content (the default): the same path as a named one',
        () async {
          final cubit = build()
            ..open(unnamed)
            ..restart(unnamed, save: save);
          expect(cubit.state.phase, PowerPhase.saving);
          await pumpEventQueue();
          expect(log, [
            'stop',
            'flush',
            'save',
            'storage',
            'installer',
            'pedal',
            'reboot',
          ]);
          await cubit.close();
        },
      );

      test(
        'empty: Restart reboots with no save, under the restart guard',
        () async {
          final states = <PowerState>[];
          final cubit = build();
          final sub = cubit.stream.listen(states.add);
          cubit
            ..open(empty)
            ..restart(empty, save: () async => log.add('save'));
          await pumpEventQueue();
          expect(log, [
            'stop',
            'flush',
            'storage',
            'installer',
            'pedal',
            'reboot',
          ]);
          // Nothing is written, so the save has no session step.
          expect(states.map((s) => (s.phase, s.step)), [
            (PowerPhase.options, null),
            (PowerPhase.saving, PowerStep.stopPlayback),
            (PowerPhase.saving, PowerStep.saveSettings),
            (PowerPhase.saving, PowerStep.finishOnDisk),
            (PowerPhase.goodbye, null),
          ]);
          expect(states.last.session, isNull);
          expect(states.last.savedAt, isNull);
          expect(
            guards.blockers(GuardKind.capture, const GuardScope.internal()),
            [
              isA<ActiveOperation>().having(
                (op) => op.kind,
                'kind',
                GuardKind.restart,
              ),
            ],
          );
          await sub.cancel();
          await cubit.close();
        },
      );

      test('empty: Shut down halts with no save', () async {
        final cubit = build()
          ..shutDown(empty, save: () async => log.add('save'));
        await pumpEventQueue();
        expect(log, [
          'stop',
          'flush',
          'storage',
          'installer',
          'pedal',
          'powerOff',
        ]);
        expect(
          cubit.state,
          const PowerState(
            phase: PowerPhase.goodbye,
            action: PowerAction.shutDown,
          ),
        );
        await cubit.close();
      });

      test('empty: a failed flush stays on, and Retry still halts with no '
          'save', () async {
        final attempts = <bool>[];
        final cubit = build(
          flush: ({required retry}) {
            attempts.add(retry);
            if (!retry) throw StateError('unconfirmed');
          },
        )..shutDown(empty, save: () async => log.add('save'));
        await pumpEventQueue();
        expect(cubit.state.phase, PowerPhase.saveFailed);
        cubit.retry(empty, save: save);
        await pumpEventQueue();
        expect(attempts, [false, true]);
        expect(log, [
          'stop',
          'stop',
          'storage',
          'installer',
          'pedal',
          'powerOff',
        ]);
        await cubit.close();
      });

      test('empty: content that appears between a failure and Retry is '
          'saved on Retry', () async {
        var failFlush = true;
        final repairs = <bool>[];
        final cubit = build(
          flush: ({required retry}) {
            log.add('flush');
            repairs.add(retry);
            if (failFlush) throw StateError('unconfirmed');
          },
        )..restart(empty, save: () async => log.add('save'));
        await pumpEventQueue();
        expect(cubit.state.phase, PowerPhase.saveFailed);
        failFlush = false;
        cubit.retry(unnamed, save: () async => log.add('save'));
        await pumpEventQueue();
        expect(cubit.state.session, 'New session 5');
        expect(log, [
          'stop',
          'flush',
          'stop',
          'flush',
          'save',
          'storage',
          'installer',
          'pedal',
          'reboot',
        ]);
        expect(repairs, [false, true]);
        await cubit.close();
      });

      test('empty: a session named between a failure and Retry is saved '
          'on Retry', () async {
        var failFlush = true;
        final cubit = build(
          flush: ({required retry}) {
            if (failFlush) throw StateError('unconfirmed');
          },
        )..shutDown(empty, save: () async => log.add('save'));
        await pumpEventQueue();
        failFlush = false;
        cubit.retry(namedEmpty, save: () async => log.add('save'));
        await pumpEventQueue();
        expect(log, [
          'stop',
          'stop',
          'save',
          'storage',
          'installer',
          'pedal',
          'powerOff',
        ]);
        await cubit.close();
      });

      test('empty: a take still refuses', () async {
        final cubit = build()
          ..restart(
            const PowerSnapshot(takeInFlight: true, sessionHasContent: false),
            save: save,
          );
        await pumpEventQueue();
        expect(
          cubit.state,
          const PowerState(
            phase: PowerPhase.refuse,
            refusal: PowerRefusal.take,
          ),
        );
        expect(log, isEmpty);
        await cubit.close();
      });
    });

    group('while a performance is recorded (SEG-275)', () {
      const recording = PowerSnapshot(
        recording: true,
        take: '/take',
        currentSessionName: 'set',
      );
      const ending = PowerSnapshot(
        recordingEnding: true,
        take: '/take',
        currentSessionName: 'set',
      );

      /// Opens the question and lets the hold on its answer pass.
      PowerCubit asked() {
        final cubit = build();
        withClock(Clock(() => DateTime(2025)), () => cubit.press(recording));
        return cubit;
      }

      PowerRecording performance({
        Future<Duration?> Function()? finish,
        Future<void> Function(void Function(int) onProgress)? deliver,
        String take = '/take',
      }) => PowerRecording(
        take: take,
        finish: () async {
          log.add('finish');
          return await finish?.call();
        },
        deliver: (onProgress) async {
          log.add('stems');
          await deliver?.call(onProgress);
        },
      );

      test('a press asks; no leaves everything as it was', () async {
        final cubit = build()..press(recording);
        expect(
          cubit.state,
          const PowerState(
            phase: PowerPhase.confirmRecording,
            action: PowerAction.shutDown,
          ),
        );
        cubit
          ..press(recording) // A second press does nothing.
          ..dismiss();
        expect(cubit.state, const PowerState());
        await pumpEventQueue();
        expect(log, isEmpty);
        await cubit.close();
      });

      for (final action in PowerAction.values) {
        test('yes, ${action.name}: the recording first, then the session, the '
            'stems and the goodbye, once', () async {
          final cubit = build();
          withClock(Clock(() => DateTime(2025)), () {
            if (action == PowerAction.shutDown) {
              cubit.press(recording);
            } else {
              cubit.restart(recording, save: save);
            }
          });
          expect(cubit.state.phase, PowerPhase.confirmRecording);
          expect(cubit.state.action, action);
          final states = <PowerState>[];
          final sub = cubit.stream.listen(states.add);
          for (var i = 0; i < 2; i++) {
            cubit.saveRecording(
              recording,
              save: save,
              recording: performance(
                deliver: (onProgress) async => onProgress(40),
              ),
            );
          }
          await pumpEventQueue();
          expect(log, [
            'finish',
            'stop',
            'flush',
            'save',
            'stems',
            'storage',
            'installer',
            'pedal',
            if (action == PowerAction.restart) 'reboot' else 'powerOff',
          ]);
          expect(
            [
              for (final s in states)
                if (s.phase == PowerPhase.saving) (s.step, s.stemsPercent),
            ],
            [
              (PowerStep.finishRecording, null),
              (PowerStep.stopPlayback, null),
              (PowerStep.saveSettings, null),
              (PowerStep.writeSession, null),
              (PowerStep.renderStems, null),
              (PowerStep.renderStems, 40),
              (PowerStep.finishOnDisk, null),
            ],
          );
          await sub.cancel();
          await cubit.close();
        });
      }

      for (final (name, error, failure) in [
        (
          'fails',
          const FileSystemException('stuck') as Exception,
          PowerFailure.recording,
        ),
        (
          'loses its USB drive',
          const PerformanceTakeNotSaved('/usb/take', driveLost: true),
          PowerFailure.recordingDrive,
        ),
        (
          'its drive did not write',
          const PerformanceTakeNotSaved('/usb/take', writeFailed: true),
          PowerFailure.recordingIncomplete,
        ),
      ]) {
        test('a recording that $name keeps Segno on, nothing else touched; '
            'Retry tries again only what can end better', () async {
          var broken = true;
          final cubit = asked()
            ..saveRecording(
              recording,
              save: save,
              recording: performance(
                finish: () async => broken ? throw error : null,
              ),
            );
          await pumpEventQueue();
          expect(cubit.state.phase, PowerPhase.saveFailed);
          expect(cubit.state.failure, failure);
          expect(log, ['finish']);

          broken = false;
          cubit.retry(recording, save: save);
          await pumpEventQueue();
          if (failure.canRetry) {
            expect(log.where((e) => e == 'finish'), hasLength(2));
            expect(log.last, 'powerOff');
          } else {
            expect(log, ['finish']);
            expect(cubit.state.phase, PowerPhase.saveFailed);
          }
          await cubit.close();
        });
      }

      test('a recording that never finishes gives up after its limit', () {
        fakeAsync((async) {
          final cubit = asked()
            ..saveRecording(
              recording,
              save: save,
              recording: performance(
                finish: () => Completer<Duration?>().future,
              ),
            );
          async.elapse(PowerCubit.recordingLimit);
          expect(cubit.state.phase, PowerPhase.saveFailed);
          expect(cubit.state.failure, PowerFailure.recordingSlow);
          expect(log, ['finish']);
          unawaited(cubit.close());
          async.flushMicrotasks();
        });
      });

      test('one still being saved at Stay on is waited for by the next '
          'shutdown, which says when it failed; the one after goes', () {
        fakeAsync((async) {
          var finish = Completer<Duration?>();
          final cubit = asked()
            ..saveRecording(
              recording,
              save: save,
              recording: performance(finish: () => finish.future),
            );
          async.elapse(PowerCubit.recordingLimit);
          cubit.dismiss();
          log.clear();
          finish = Completer<Duration?>()
            ..completeError(
              const PerformanceTakeNotSaved('/take', writeFailed: true),
            );
          cubit
            ..open(named)
            ..shutDown(named, save: save);
          async.flushMicrotasks();
          expect(cubit.state.failure, PowerFailure.recordingIncomplete);
          expect(log, ['finish']);

          log.clear();
          cubit
            ..dismiss()
            ..open(named)
            ..shutDown(named, save: save);
          async.elapse(const Duration(seconds: 1));
          expect(log, isNot(contains('finish')));
          expect(log.last, 'powerOff');
          unawaited(cubit.close());
          async.flushMicrotasks();
        });
      });

      for (final (outcome, stoppedAt) in const [
        ('is saved', null),
        ('is saved and had stopped by itself', Duration(minutes: 3)),
        ('fails', null),
      ]) {
        test('one still being saved at Stay on that then $outcome is asked '
            'about again only when it failed', () {
          fakeAsync((async) {
            final finish = Completer<Duration?>();
            final cubit = asked()
              ..saveRecording(
                recording,
                save: save,
                recording: performance(finish: () => finish.future),
              );
            async.elapse(PowerCubit.recordingLimit);
            expect(cubit.state.failure, PowerFailure.recordingSlow);
            cubit.dismiss();
            final fails = outcome == 'fails';
            if (fails) {
              finish.completeError(const PerformanceTakeNotSaved('/take'));
            } else {
              finish.complete(stoppedAt);
            }
            async.flushMicrotasks();

            log.clear();
            cubit
              ..open(named)
              ..shutDown(named, save: save);
            async.elapse(const Duration(seconds: 1));
            expect(log.contains('finish'), fails);
            expect(
              cubit.state.phase,
              fails ? PowerPhase.saveFailed : PowerPhase.goodbye,
            );
            unawaited(cubit.close());
            async.flushMicrotasks();
          });
        });
      }

      for (final (held, usb) in const [
        ('', false),
        (', its drive held', true),
      ]) {
        for (final saves in [true, false]) {
          test('one still being saved at Stay on refuses no later power off '
              '(${saves ? 'saving' : 'without saving'}$held): each waits for '
              'it, offers the same choice after its limit, and goes only once '
              'it is saved', () {
            fakeAsync((async) {
              final finish = Completer<Duration?>();
              final storage = PowerStorage(recording: usb);
              final snapshot = usb ? named : ending;
              final cubit = build(storage: storage);
              withClock(
                Clock(() => DateTime(2025)),
                () => cubit.press(recording),
              );
              cubit.saveRecording(
                recording,
                save: save,
                recording: performance(finish: () => finish.future),
              );
              async.elapse(PowerCubit.recordingLimit);
              expect(cubit.state.failure, PowerFailure.recordingSlow);

              void again() {
                cubit
                  ..dismiss()
                  ..open(snapshot);
                expect(cubit.state.phase, PowerPhase.options);
                if (saves) {
                  cubit.shutDown(snapshot, save: save);
                } else {
                  withClock(Clock(() => DateTime(2025)), cubit.askToDiscard);
                  cubit.shutDownWithoutSaving(snapshot);
                }
                async.flushMicrotasks();
                expect(cubit.state.phase, PowerPhase.saving);
                expect(cubit.state.step, PowerStep.finishRecording);
              }

              for (var i = 0; i < 2; i++) {
                log.clear();
                again();
                async.elapse(PowerCubit.recordingLimit);
                expect(cubit.state.phase, PowerPhase.saveFailed);
                expect(cubit.state.failure, PowerFailure.recordingSlow);
                expect(cubit.state.failure.canRetry, isTrue);
                expect(log, ['finish']);
              }

              again();
              storage.recording = false;
              finish.complete();
              async.elapse(const Duration(seconds: 1));
              expect(log.last, 'powerOff');
              unawaited(cubit.close());
              async.flushMicrotasks();
            });
          });
        }
      }

      group('one still being saved when another is recorded', () {
        const second = PowerSnapshot(
          recording: true,
          take: '/second',
          currentSessionName: 'set',
        );
        late Future<Duration?> Function() finishFirst;
        late Future<Duration?> Function() finishSecond;

        /// Leaves '/take' slow, then says yes to finishing '/second'.
        PowerCubit bothAsked(FakeAsync async) {
          finishFirst = () => Completer<Duration?>().future;
          finishSecond = () async => null;
          final cubit = asked()
            ..saveRecording(
              recording,
              save: save,
              recording: performance(
                finish: () {
                  log.add('first');
                  return finishFirst();
                },
              ),
            );
          async.elapse(PowerCubit.recordingLimit);
          expect(cubit.state.failure, PowerFailure.recordingSlow);
          cubit.dismiss();
          log.clear();
          withClock(Clock(() => DateTime(2025)), () => cubit.press(second));
          expect(cubit.state.phase, PowerPhase.confirmRecording);
          return cubit;
        }

        void saveSecond(PowerCubit cubit, FakeAsync async) {
          cubit.saveRecording(
            second,
            save: save,
            recording: performance(
              take: '/second',
              finish: () {
                log.add('second');
                return finishSecond();
              },
            ),
          );
          async.flushMicrotasks();
        }

        test('is finished after it, and its failure said; Retry tries that '
            'one again, then goes', () {
          fakeAsync((async) {
            final cubit = bothAsked(async);
            finishFirst = () async => throw const FileSystemException('bad');
            saveSecond(cubit, async);
            expect(log, ['finish', 'second', 'finish', 'first']);
            expect(cubit.state.phase, PowerPhase.saveFailed);
            expect(cubit.state.failure, PowerFailure.recording);

            log.clear();
            finishFirst = () async => null;
            cubit.retry(named, save: save);
            async.elapse(const Duration(seconds: 1));
            expect(log.take(3), ['finish', 'first', 'stop']);
            expect(log.last, 'powerOff');
            unawaited(cubit.close());
            async.flushMicrotasks();
          });
        });

        test('is not forgotten when that one is slow too', () {
          fakeAsync((async) {
            final cubit = bothAsked(async);
            final slow = Completer<Duration?>();
            finishSecond = () => slow.future;
            saveSecond(cubit, async);
            async.elapse(PowerCubit.recordingLimit);
            expect(cubit.state.failure, PowerFailure.recordingSlow);
            cubit.dismiss();
            slow.complete();
            async.flushMicrotasks();

            log.clear();
            finishFirst = () async =>
                throw const PerformanceTakeNotSaved('/take', driveLost: true);
            cubit
              ..open(named)
              ..shutDown(named, save: save);
            async.flushMicrotasks();
            expect(log, ['finish', 'first']);
            expect(cubit.state.failure, PowerFailure.recordingDrive);
            unawaited(cubit.close());
            async.flushMicrotasks();
          });
        });

        test(
          'is dropped without a word once it is no longer in its folder',
          () {
            fakeAsync((async) {
              final cubit = bothAsked(async);
              finishFirst = () async =>
                  throw const PerformanceTakeNotSaved('/take', moved: true);
              saveSecond(cubit, async);
              async.elapse(const Duration(seconds: 1));
              expect(log.take(5), [
                'finish',
                'second',
                'finish',
                'first',
                'stop',
              ]);
              expect(log.last, 'powerOff');
              unawaited(cubit.close());
              async.flushMicrotasks();
            });
          },
        );

        test('does not let a power off pass over that one being saved', () {
          fakeAsync((async) {
            final cubit = bothAsked(async)
              ..dismiss()
              ..press(
                const PowerSnapshot(recordingEnding: true, take: '/second'),
              );
            expect(cubit.state.refusal, PowerRefusal.take);
            cubit
              ..dismiss()
              ..press(
                const PowerSnapshot(recordingEnding: true, take: '/take'),
              );
            expect(cubit.state.phase, PowerPhase.options);
            unawaited(cubit.close());
            async.flushMicrotasks();
          });
        });
      });

      test('one still being saved at Stay on that is then renamed or deleted '
          'is not asked about again', () {
        fakeAsync((async) {
          final finish = Completer<Duration?>();
          final cubit = asked()
            ..saveRecording(
              recording,
              save: save,
              recording: performance(finish: () => finish.future),
            );
          async.elapse(PowerCubit.recordingLimit);
          cubit.dismiss();
          finish.completeError(
            const PerformanceTakeNotSaved('/take', moved: true),
          );
          async.flushMicrotasks();
          log.clear();
          cubit
            ..open(named)
            ..shutDown(named, save: save);
          async.elapse(const Duration(seconds: 1));
          expect(log, isNot(contains('finish')));
          expect(log.last, 'powerOff');
          unawaited(cubit.close());
          async.flushMicrotasks();
        });
      });

      test('one that is only starting, its USB drive held, refuses', () async {
        final storage = PowerStorage(recording: true);
        final cubit = build(storage: storage)..open(named);
        expect(cubit.state.refusal, PowerRefusal.take);
        cubit.dismiss();
        storage.recording = false;
        cubit.open(named);
        expect(cubit.state.phase, PowerPhase.options);
        storage.recording = true;
        cubit.shutDown(named, save: save);
        expect(cubit.state.refusal, PowerRefusal.take);
        await pumpEventQueue();
        expect(log, isEmpty);
        await cubit.close();
      });

      test('while the stems are written nothing else may start, and what was '
          'saved stays saved', () async {
        final stems = Completer<void>();
        final cubit = asked()
          ..saveRecording(
            recording,
            save: save,
            recording: performance(deliver: (_) => stems.future),
          );
        await pumpEventQueue();
        expect(cubit.state.step, PowerStep.renderStems);
        for (final kind in [GuardKind.sessionApply, GuardKind.sessionWrite]) {
          expect(
            guards.blockers(kind, const GuardScope.internal()),
            isNotEmpty,
          );
        }
        stems.complete();
        await pumpEventQueue();
        expect(log.last, 'powerOff');
        await cubit.close();
      });

      test('a session that is not saved keeps Segno on; Retry goes on while '
          'the stems still render', () async {
        final cubit = asked()
          ..saveRecording(
            recording,
            save: failingSave,
            recording: performance(),
          );
        await pumpEventQueue();
        expect(cubit.state.phase, PowerPhase.saveFailed);
        expect(cubit.state.failure, PowerFailure.session);
        expect(log, ['finish', 'stop', 'flush', 'save']);
        cubit.retry(ending, save: save);
        expect(cubit.state.phase, PowerPhase.saving);
        expect(
          cubit.state.step,
          PowerStep.saveSettings,
          reason: 'the recording is saved already',
        );
        expect(log.where((e) => e == 'finish'), hasLength(1));
        await pumpEventQueue();
        expect(log, isNot(contains('powerOff')));
        await cubit.close();
      });

      test('a recording that ended by itself under the question is waited '
          'for, not refused', () async {
        final cubit = asked()
          ..saveRecording(ending, save: save, recording: performance());
        await pumpEventQueue();
        expect(log.first, 'finish');
        expect(log.last, 'powerOff');
        await cubit.close();
      });

      test('stems that fail do not keep Segno on', () async {
        final cubit = asked()
          ..saveRecording(
            recording,
            save: save,
            recording: performance(
              deliver: (_) async => throw StateError('render'),
            ),
          );
        await pumpEventQueue();
        expect(log.last, 'powerOff');
        await cubit.close();
      });

      for (final action in PowerAction.values) {
        test('one that starts behind Power options is asked about first, and '
            'its yes saves both: ${action.name}', () async {
          final cubit = build();
          await clocked(() async {
            cubit.open(named);
            switch (action) {
              case PowerAction.shutDown:
                cubit.shutDown(recording, save: save);
              case PowerAction.restart:
                cubit.restart(recording, save: save);
            }
            expect(
              cubit.state,
              PowerState(phase: PowerPhase.confirmRecording, action: action),
            );
            now = now.add(PowerCubit.turnedHold);
            cubit.saveRecording(
              recording,
              save: save,
              recording: performance(),
            );
            await pumpEventQueue();
          });
          expect(log, containsAllInOrder(['finish', 'save', 'stems']));
          await cubit.close();
        });

        test('one that had stopped by itself is told of before anything else '
            'stops, then goes on: ${action.name}', () async {
          const length = Duration(minutes: 12, seconds: 8);
          final cubit = build();
          await clocked(() async {
            switch (action) {
              case PowerAction.shutDown:
                cubit.press(recording);
              case PowerAction.restart:
                cubit.restart(recording, save: save);
            }
            now = now.add(PowerCubit.turnedHold);
            cubit.saveRecording(
              ending,
              save: save,
              recording: performance(finish: () async => length),
            );
            await pumpEventQueue();
            expect(
              cubit.state,
              PowerState(
                phase: PowerPhase.recordingStopped,
                action: action,
                recordingLength: length,
              ),
            );
            expect(log, ['finish']);

            // The second of two taps on Save and shut down.
            cubit.goOn(ending, save: save);
            expect(cubit.state.phase, PowerPhase.recordingStopped);
            now = now.add(PowerCubit.turnedHold);
            cubit
              ..goOn(ending, save: save)
              ..goOn(ending, save: save);
            await pumpEventQueue();
          });
          expect(log, [
            'finish',
            'stop',
            'flush',
            'save',
            'stems',
            'storage',
            'installer',
            'pedal',
            if (action == PowerAction.restart) 'reboot' else 'powerOff',
          ]);
          await cubit.close();
        });
      }

      test('one that had stopped by itself and is not saved says only that it '
          'failed', () async {
        final phases = <PowerPhase>[];
        final cubit = asked();
        final sub = cubit.stream.listen((state) => phases.add(state.phase));
        cubit.saveRecording(
          ending,
          save: save,
          recording: performance(
            finish: () async =>
                throw const PerformanceTakeNotSaved('/take', writeFailed: true),
          ),
        );
        await pumpEventQueue();
        expect(cubit.state.phase, PowerPhase.saveFailed);
        expect(cubit.state.failure, PowerFailure.recordingIncomplete);
        expect(phases, isNot(contains(PowerPhase.recordingStopped)));
        expect(log, ['finish']);
        await sub.cancel();
        await cubit.close();
      });

      test('leaving the word that it stopped keeps Segno on with nothing else '
          'touched', () async {
        final cubit = asked()
          ..saveRecording(
            ending,
            save: save,
            recording: performance(finish: () async => Duration.zero),
          );
        await pumpEventQueue();
        cubit
          ..dismiss()
          ..goOn(ending, save: save);
        await pumpEventQueue();
        expect(cubit.state, const PowerState());
        expect(log, ['finish']);
        await cubit.close();
      });

      test('one that starts behind the question of going without saving '
          'refuses its answer, touching nothing', () async {
        for (final snapshot in const [recording, ending]) {
          final cubit = build();
          await clocked(() async {
            cubit
              ..open(named)
              ..askToDiscard();
            now = now.add(PowerCubit.turnedHold);
            cubit.shutDownWithoutSaving(snapshot);
            await pumpEventQueue();
          });
          expect(cubit.state.refusal, PowerRefusal.take);
          expect(log, isEmpty);
          await cubit.close();
        }
      });

      test('going without saving still waits for one that was slow to save, '
          'and keeps its choice when that had stopped by itself', () {
        fakeAsync((async) {
          var finish = Completer<Duration?>();
          final cubit = asked()
            ..saveRecording(
              recording,
              save: save,
              recording: performance(finish: () => finish.future),
            );
          async.elapse(PowerCubit.recordingLimit);
          cubit.dismiss();
          log.clear();
          finish = Completer()..complete(const Duration(minutes: 1));
          cubit
            ..open(named)
            ..askToDiscard();
          async.elapse(PowerCubit.turnedHold);
          cubit.shutDownWithoutSaving(named);
          async.flushMicrotasks();
          expect(cubit.state.phase, PowerPhase.recordingStopped);
          async.elapse(PowerCubit.turnedHold);
          cubit.goOn(named, save: save);
          async.elapse(const Duration(seconds: 1));
          expect(log.first, 'finish');
          expect(log, isNot(contains('save')));
          expect(log.last, 'powerOff');
          unawaited(cubit.close());
          async.flushMicrotasks();
        });
      });

      test('a loop take refuses the answer too, while the recording is saved '
          'or not', () async {
        for (final snapshot in const [
          PowerSnapshot(recording: true, takeInFlight: true),
          PowerSnapshot(recordingEnding: true, takeInFlight: true),
        ]) {
          final cubit = asked()
            ..saveRecording(snapshot, save: save, recording: performance());
          expect(cubit.state.refusal, PowerRefusal.take);
          expect(log, isEmpty);
          await cubit.close();
        }
      });

      test('a tap already on its way does not answer the question', () async {
        final cubit = build();
        await clocked(() async {
          cubit
            ..restart(recording, save: save)
            ..saveRecording(recording, save: save, recording: performance());
          expect(cubit.state.phase, PowerPhase.confirmRecording);
          now = now.add(PowerCubit.turnedHold);
          cubit.saveRecording(recording, save: save, recording: performance());
          expect(cubit.state.phase, PowerPhase.saving);
          await pumpEventQueue();
        });
        await cubit.close();
      });

      test('a loop take, an update and a transfer still refuse', () async {
        final cubit = build();
        for (final (snapshot, refusal) in const [
          (
            PowerSnapshot(recording: true, takeInFlight: true),
            PowerRefusal.take,
          ),
          (
            PowerSnapshot(recording: true, updateInFlight: true),
            PowerRefusal.update,
          ),
          (
            PowerSnapshot(recording: true, transferInFlight: true),
            PowerRefusal.transfer,
          ),
        ]) {
          cubit.press(snapshot);
          expect(cubit.state.refusal, refusal);
          cubit.dismiss();
        }
        await cubit.close();
      });
    });

    group('shut down without saving (SEG-176)', () {
      const unsaved = PowerSnapshot(currentSessionName: 'set', unsaved: true);

      /// The question, past the moment it ignores its answer.
      Future<void> ask(PowerCubit cubit) async {
        cubit
          ..open(named)
          ..askToDiscard();
        expect(cubit.state.phase, PowerPhase.confirmDiscard);
        now = now.add(PowerCubit.turnedHold);
      }

      test(
        'asks, then runs every step but the session write; the goodbye '
        'names nothing saved',
        () => clocked(() async {
          final steps = <PowerStep>[];
          final cubit = build();
          final sub = cubit.stream.listen((state) {
            if (state.step case final step?) steps.add(step);
          });
          await ask(cubit);
          expect(log, isEmpty);
          cubit.shutDownWithoutSaving(named);
          await pumpEventQueue();
          expect(log, [
            'stop',
            'flush',
            'storage',
            'installer',
            'pedal',
            'powerOff',
          ]);
          expect(steps, [
            PowerStep.stopPlayback,
            PowerStep.saveSettings,
            PowerStep.finishOnDisk,
          ]);
          expect(
            cubit.state,
            const PowerState(
              phase: PowerPhase.goodbye,
              action: PowerAction.shutDown,
            ),
          );
          await sub.cancel();
          await cubit.close();
        }),
      );

      test(
        'Go back returns to Power options, whose Shut down saves',
        () => clocked(() async {
          final cubit = build();
          await ask(cubit);
          cubit.keepSession();
          expect(cubit.state, const PowerState(phase: PowerPhase.options));
          cubit.shutDown(named, save: save);
          await pumpEventQueue();
          expect(log, contains('save'));
          await cubit.close();
        }),
      );

      test(
        'a dismissal drops the question; nothing halts',
        () => clocked(() async {
          final cubit = build();
          await ask(cubit);
          cubit
            ..dismiss()
            ..shutDownWithoutSaving(named);
          await pumpEventQueue();
          expect(cubit.state.phase, PowerPhase.idle);
          expect(log, isEmpty);
          await cubit.close();
        }),
      );

      for (final action in PowerAction.values) {
        test(
          'a tap or an encoder press already on its way as Power options '
          'open does not commit: ${action.name}',
          () => clocked(() async {
            final cubit = build();
            void commit() => switch (action) {
              PowerAction.shutDown => cubit.shutDown(unsaved, save: save),
              PowerAction.restart => cubit.restart(unsaved, save: save),
            };
            cubit
              ..press(unsaved)
              ..askToDiscard();
            commit();
            await pumpEventQueue();
            expect(cubit.state.phase, PowerPhase.options);
            expect(log, isEmpty);
            now = now.add(PowerCubit.turnedHold);
            commit();
            await pumpEventQueue();
            expect(cubit.state.phase, PowerPhase.goodbye);
            await cubit.close();
          }),
        );
      }

      test('a clock set back does not leave the buttons dead', () async {
        final cubit = build();
        await clocked(() async {
          cubit.press(named);
          now = now.subtract(const Duration(minutes: 5));
          cubit.shutDown(named, save: save);
          await pumpEventQueue();
        });
        expect(cubit.state.phase, PowerPhase.goodbye);
        await cubit.close();
      });

      test(
        'the second tap of two on the button does not answer',
        () => clocked(() async {
          final cubit = build()
            ..open(named)
            ..askToDiscard()
            ..shutDownWithoutSaving(named);
          await pumpEventQueue();
          expect(cubit.state.phase, PowerPhase.confirmDiscard);
          expect(log, isEmpty);
          await cubit.close();
        }),
      );

      test(
        'cannot be reached past the question, and a take still refuses',
        () => clocked(() async {
          final cubit = build()..shutDownWithoutSaving(named);
          expect(cubit.state.phase, PowerPhase.idle);
          await ask(cubit);
          cubit.shutDownWithoutSaving(const PowerSnapshot(takeInFlight: true));
          await pumpEventQueue();
          expect(cubit.state.refusal, PowerRefusal.take);
          expect(log, isEmpty);
          await cubit.close();
        }),
      );

      test(
        'Retry after a failed flush asks again, then repairs',
        () => clocked(() async {
          final cubit = build(
            flush: ({required retry}) {
              log.add('flush');
              if (!retry) throw StateError('unconfirmed');
            },
          );
          await ask(cubit);
          cubit.shutDownWithoutSaving(named);
          await pumpEventQueue();
          expect(cubit.state.phase, PowerPhase.saveFailed);
          expect(cubit.state.session, isNull);
          cubit.retry(unsaved, save: save);
          expect(
            cubit.state,
            const PowerState(
              phase: PowerPhase.confirmDiscard,
              action: PowerAction.shutDown,
            ),
          );
          now = now.add(PowerCubit.turnedHold);
          cubit.shutDownWithoutSaving(unsaved);
          await pumpEventQueue();
          expect(log, isNot(contains('save')));
          expect(log.last, 'powerOff');
          await cubit.close();
        }),
      );
    });

    test('the save is not dismissible and ignores every input', () async {
      final saving = Completer<void>();
      final cubit = build()
        ..shutDown(
          named,
          save: () async {
            log.add('save');
            await saving.future;
          },
        );
      await pumpEventQueue();
      expect(cubit.state.phase, PowerPhase.saving);
      expect(cubit.state.isUiUp, isTrue);
      expect(cubit.state.isDismissible, isFalse);
      cubit
        ..open(named)
        ..dismiss()
        ..restart(named, save: save)
        ..retry(named, save: save);
      saving.complete();
      await pumpEventQueue();
      expect(log, [
        'stop',
        'flush',
        'save',
        'storage',
        'installer',
        'pedal',
        'powerOff',
      ]);
      await cubit.close();
    });

    test(
      'with a storage lease held, reboot waits until it is released',
      () async {
        final released = Completer<void>();
        final cubit = build(
          storageSettled: () {
            log.add('storage');
            return released.future;
          },
        )..restart(named, save: save);
        await pumpEventQueue();
        expect(log, ['stop', 'flush', 'save', 'storage']);
        expect(cubit.state.phase, PowerPhase.saving);
        released.complete();
        await pumpEventQueue();
        expect(log, [
          'stop',
          'flush',
          'save',
          'storage',
          'installer',
          'pedal',
          'reboot',
        ]);
        await cubit.close();
      },
    );

    test('a lease that never releases keeps Segno on, guard released', () {
      fakeAsync((async) {
        final cubit = build(
          storageSettled: () {
            log.add('storage');
            return Completer<void>().future;
          },
        )..restart(named, save: save);
        async
          ..flushMicrotasks()
          ..elapse(PowerCubit.storageSettleLimit)
          ..flushMicrotasks();
        expect(cubit.state.phase, PowerPhase.saveFailed);
        expect(log, isNot(contains('reboot')));
        expect(
          guards.blockers(GuardKind.capture, const GuardScope.internal()),
          isEmpty,
        );
        unawaited(cubit.close());
      });
    });

    test('holds the restart guard after the save, so no capture can '
        'start', () async {
      final cubit = build()..restart(named, save: save);
      await pumpEventQueue();
      expect(guards.blockers(GuardKind.capture, const GuardScope.internal()), [
        isA<ActiveOperation>().having(
          (op) => op.kind,
          'kind',
          GuardKind.restart,
        ),
      ]);
      await cubit.close();
      expect(guards.active, isEmpty);
    });

    test('an operation still holding a guard after the save keeps Segno '
        'on', () async {
      final cubit = build()
        ..restart(
          named,
          save: () async {
            guards.enter(
              GuardKind.sessionWrite,
              const GuardScope.internal(),
              purpose: 'save',
            );
          },
        );
      await pumpEventQueue();
      expect(cubit.state.phase, PowerPhase.saveFailed);
      expect(log, ['stop', 'flush']);
      await cubit.close();
    });

    test('closing during the save never sends a late halt', () async {
      final saving = Completer<void>();
      final cubit = build()..shutDown(named, save: () => saving.future);
      await pumpEventQueue();
      await cubit.close();
      saving.complete();
      await pumpEventQueue();
      expect(log, ['stop', 'flush']);
    });

    group('a reset that fails (SEG-175)', () {
      late bool fail;
      late bool installing;

      setUp(() {
        fail = true;
        installing = false;
      });

      Future<PowerCubit> failed(PowerAction action) async {
        Future<void> reset() async {
          log.add('reset');
          if (fail) throw StateError('helper');
        }

        final cubit = build(
          powerOff: reset,
          reboot: reset,
          updateInstalling: () async {
            log.add('installer');
            return installing;
          },
        );
        if (action == PowerAction.restart) {
          cubit.restart(named, save: save);
        } else {
          cubit.shutDown(named, save: save);
        }
        await pumpEventQueue();
        return cubit;
      }

      for (final action in PowerAction.values) {
        test('${action.name}: leaves the goodbye face for Stay on / Retry, '
            'and Retry runs only the reset again', () async {
          final cubit = await failed(action);
          expect(cubit.state.phase, PowerPhase.resetFailed);
          expect(cubit.state.action, action);
          expect(cubit.state.isDismissible, isTrue);
          final savedAt = cubit.state.savedAt;
          expect(savedAt, isNotNull);

          log.clear();
          cubit.retry(named, save: save);
          await pumpEventQueue();
          expect(cubit.state.phase, PowerPhase.resetFailed);
          expect(log, ['installer', 'pedal', 'reset']);

          log.clear();
          fail = false;
          cubit.retry(named, save: save);
          await pumpEventQueue();
          expect(
            cubit.state,
            PowerState(
              phase: PowerPhase.goodbye,
              action: action,
              session: 'set',
              savedAt: savedAt,
            ),
          );
          expect(log, ['installer', 'pedal', 'reset']);
          await cubit.close();
        });
      }

      test('Stay on lights the pedal again and frees the rig', () async {
        final cubit = await failed(PowerAction.shutDown);
        expect(guards.active, isNotEmpty);
        expect(log, isNot(contains('pedal back')));

        cubit.dismiss();
        expect(cubit.state, const PowerState());
        expect(log.last, 'pedal back');
        expect(guards.active, isEmpty);

        // The next shutdown saves again.
        log.clear();
        fail = false;
        cubit.shutDown(named, save: save);
        await pumpEventQueue();
        expect(log, contains('save'));
        expect(cubit.state.phase, PowerPhase.goodbye);
        await cubit.close();
      });

      test('a Retry asks RAUC first: its own install refuses with no goodbye '
          'face', () async {
        final cubit = await failed(PowerAction.shutDown);
        final phases = <PowerPhase>[];
        final sub = cubit.stream.listen((s) => phases.add(s.phase));
        installing = true;
        log.clear();
        cubit.retry(named, save: save);
        await pumpEventQueue();

        expect(phases, [PowerPhase.refuse]);
        expect(cubit.state.refusal, PowerRefusal.update);
        expect(log, ['installer', 'pedal back']);
        expect(guards.active, isEmpty);
        await sub.cancel();
        await cubit.close();
      });

      test('two Retry taps reset once; Stay on before the answer resets '
          'nothing', () async {
        final cubit = await failed(PowerAction.shutDown);
        fail = false;
        log.clear();
        cubit
          ..retry(named, save: save)
          ..dismiss();
        await pumpEventQueue();
        expect(log, isNot(contains('reset')));
        await cubit.close();

        fail = true;
        final again = await failed(PowerAction.shutDown);
        fail = false;
        log.clear();
        again
          ..retry(named, save: save)
          ..retry(named, save: save);
        await pumpEventQueue();
        expect(log.where((step) => step == 'reset'), hasLength(1));
        await again.close();
      });

      test('a Retry during an update install refuses, with the pedal lit '
          'and the rig free', () async {
        final cubit = await failed(PowerAction.restart)
          ..retry(update, save: save);
        expect(cubit.state.refusal, PowerRefusal.update);
        expect(log.last, 'pedal back');
        expect(guards.active, isEmpty);
        await cubit.close();
      });
    });

    group("RAUC's own install (#1498)", () {
      for (final (name, commit) in [
        ('Restart', (PowerCubit cubit) => cubit.restart(named, save: save)),
        ('Shut down', (PowerCubit cubit) => cubit.shutDown(named, save: save)),
      ]) {
        test('$name: an install found after the save refuses before the '
            'goodbye face, and releases the restart guard', () async {
          final cubit = build(
            updateInstalling: () async {
              log.add('installer');
              return true;
            },
          );
          final phases = <PowerPhase>[];
          final sub = cubit.stream.listen((s) => phases.add(s.phase));
          commit(cubit);
          await pumpEventQueue();

          expect(
            cubit.state,
            const PowerState(
              phase: PowerPhase.refuse,
              refusal: PowerRefusal.update,
            ),
          );
          expect(phases, isNot(contains(PowerPhase.goodbye)));
          expect(log, ['stop', 'flush', 'save', 'storage', 'installer']);
          expect(guards.active, isEmpty);

          // Keep playing returns to the rig, and the next press asks again.
          cubit.dismiss();
          expect(cubit.state.phase, PowerPhase.idle);
          await sub.cancel();
          await cubit.close();
        });
      }

      test('a helper refusal at the reset leaves the goodbye face for the '
          'update refusal', () async {
        final cubit = build(
          reboot: () async {
            log.add('reboot');
            throw const UpdateInstallingException('RAUC is installing');
          },
        )..restart(named, save: save);
        await pumpEventQueue();

        expect(
          cubit.state,
          const PowerState(
            phase: PowerPhase.refuse,
            refusal: PowerRefusal.update,
          ),
        );
        expect(log, [
          'stop',
          'flush',
          'save',
          'storage',
          'installer',
          'pedal',
          'reboot',
          'pedal back',
        ]);
        expect(guards.active, isEmpty);
        await cubit.close();
      });

      test('a failed question reads as no install: the helper asks again '
          'at the reset', () async {
        final cubit = build(
          updateInstalling: () async => throw StateError('no helper'),
        )..shutDown(named, save: save);
        await pumpEventQueue();

        expect(cubit.state.phase, PowerPhase.goodbye);
        expect(log.last, 'powerOff');
        await cubit.close();
      });

      test('closing while the installer is asked sends no halt', () async {
        final answer = Completer<bool>();
        final cubit = build(updateInstalling: () => answer.future)
          ..shutDown(named, save: save);
        await pumpEventQueue();
        await cubit.close();
        answer.complete(false);
        await pumpEventQueue();

        expect(log, isNot(contains('pedal')));
        expect(log, isNot(contains('powerOff')));
      });
    });

    test('markHold delays the halt until after the terminal face', () {
      fakeAsync((async) {
        final cubit = build(markHold: const Duration(seconds: 2))
          ..shutDown(named, save: save);
        async.flushMicrotasks();
        expect(cubit.state.phase, PowerPhase.goodbye);
        expect(log, isNot(contains('powerOff')));
        async
          ..elapse(const Duration(seconds: 2))
          ..flushMicrotasks();
        expect(log.last, 'powerOff');
        unawaited(cubit.close());
        async.flushMicrotasks();
      });
    });
  });
}
