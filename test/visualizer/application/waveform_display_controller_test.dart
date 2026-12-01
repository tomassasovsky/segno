import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:screen_link_client/screen_link_client.dart';
import 'package:segno/appliance/power_off/power_step.dart';
import 'package:segno/visualizer/application/waveform_display_controller.dart';

import '../../helpers/test_log.dart';

class _Looper extends Mock implements LooperRepository;

class _Window implements MainScreenLink {
  Completer<bool>? opening;
  Completer<void>? failingFrame;
  int opens = 0;
  int closes = 0;
  int closeFailures = 0;
  Completer<void>? closing;
  final frames = <String>[];
  final progresses = <double>[];
  final readouts = <PerformanceReadout>[];

  bool isOpen = false;

  @override
  Future<bool> ping() async => false;

  @override
  void Function()? onWindowReady;

  @override
  void Function()? onWindowActivity;

  @override
  void Function(({double x, double y}) tap)? onCalibrationTap;

  @override
  void Function(Map<Object?, Object?> command)? onReadoutCommand;

  @override
  void showRefusal(String refusal) {}

  @override
  Future<bool> showCalibrationTarget(
    ({double x, double y})? target, {
    String label = '',
  }) async => false;

  @override
  Future<bool> open() async {
    opens++;
    return isOpen = await (opening?.future ?? Future.value(true));
  }

  @override
  Future<void> close() async {
    closes++;
    await closing?.future;
    if (closeFailures > 0) {
      closeFailures--;
      throw StateError('window enumeration failed');
    }
    isOpen = false;
  }

  @override
  Future<void> pushReadout(Map<String, Object?> value) async {
    readouts.add(PerformanceReadout.fromMap(value));
  }

  @override
  Future<void> pushWaveform(Float32List samples, double progress, String name) {
    frames.add(name);
    progresses.add(progress);
    final failure = failingFrame;
    failingFrame = null;
    return failure?.future ?? Future<void>.value();
  }
}

WaveformDisplayContext _context(int cursor) => WaveformDisplayContext(
  cursor: cursor,
  name: 'Track ${cursor + 1}',
  defaultName: true,
  mode: 'record',
  bank: 0,
  goodbye: ReadoutGoodbye.none,
);

void main() {
  late _Looper repository;
  late _Window window;
  late StreamController<LooperState> states;
  late StreamController<Playhead> playheads;
  setUp(() {
    repository = _Looper();
    window = _Window();
    states = StreamController<LooperState>.broadcast();
    playheads = StreamController<Playhead>.broadcast();
    when(() => repository.looperState).thenAnswer((_) => states.stream);
    when(() => repository.playheads).thenAnswer((_) => playheads.stream);
    when(() => repository.playhead).thenReturn(const Playhead());
    when(() => repository.lastState)
        .thenReturn(const LooperState(tracks: [Track(), Track(channel: 1)]));
  });
  tearDown(() async {
    await states.close();
    await playheads.close();
  });

  WaveformDisplayController build() => WaveformDisplayController(
    log: silentLog,
    repository: repository,
    window: ReadoutRepository(link: window),
    context: _context(0),
  );

  for (final dispose in [false, true]) {
    test('${dispose ? 'close' : 'disable'} during opening sends no frames', () {
      fakeAsync((clock) {
        window.opening = Completer<bool>();
        final display = build()..start(enabled: true);
        clock.flushMicrotasks();
        expect(window.opens, 1);
        if (dispose) {
          unawaited(display.close());
        } else {
          display.setEnabled(enabled: false);
        }
        window.opening!.complete(true);
        clock
          ..flushMicrotasks()
          ..elapse(const Duration(seconds: 1));
        expect(window.isOpen, isFalse);
        expect(window.frames, isEmpty);
        expect(window.readouts, isEmpty);
        unawaited(display.close());
        clock.flushMicrotasks();
      });
    });
  }

  test('disable and re-enable while opening follow only the latest intent', () {
    fakeAsync((clock) {
      final pending = Completer<bool>();
      window.opening = pending;
      final display = build()..start(enabled: true);
      clock.flushMicrotasks();
      display
        ..setEnabled(enabled: false)
        ..setEnabled(enabled: true);
      window.opening = null;
      pending.complete(true);
      clock
        ..flushMicrotasks()
        ..elapse(const Duration(milliseconds: 100));
      expect(window.opens, 2);
      expect(window.isOpen, isTrue);
      expect(window.frames, ['Track 1']);
      expect(window.readouts.single.selected!.channel, 0);
      unawaited(display.close());
      clock.flushMicrotasks();
      expect(clock.periodicTimerCount, 0);
      expect(clock.nonPeriodicTimerCount, 0);
    });
  });

  test('every disposal caller waits for the in-flight window to close', () {
    fakeAsync((clock) {
      window.opening = Completer<bool>();
      final display = build()..start(enabled: true);
      clock.flushMicrotasks();
      var completions = 0;
      unawaited(display.close().then((_) => completions++));
      unawaited(display.close().then((_) => completions++));
      clock.flushMicrotasks();
      expect(completions, 0);
      window.opening!.complete(true);
      clock.flushMicrotasks();
      expect(completions, 2);
      expect(window.isOpen, isFalse);
      expect(window.frames, isEmpty);
    });
  });

  for (final failures in [1, 2]) {
    test(
      'disable attempts a failed close once ($failures platform failures)',
      () {
        fakeAsync((clock) {
          final errors = <Object>[];
          runZonedGuarded(() {
            final display = build()..start(enabled: true);
            clock.flushMicrotasks();
            window.closeFailures = failures;
            display.setEnabled(enabled: false);
            clock.flushMicrotasks();
            expect(window.closes, 1);
            expect(errors, isEmpty);
            expect(states.hasListener, isFalse);
            expect(playheads.hasListener, isFalse);
            clock.elapse(const Duration(seconds: 1));
            expect(window.frames, ['Track 1']);
            expect(window.readouts, isEmpty);
            expect(window.closes, 1);
            // A new intent may retry; the failed intent must not spin.
            display.setEnabled(enabled: false);
            clock.flushMicrotasks();
            expect(window.closes, 2);
            expect(errors, isEmpty);
            unawaited(display.close());
            clock.flushMicrotasks();
            expect(window.closes, 3);
            expect(window.isOpen, isFalse);
            expect(window.onWindowReady, isNull);
          }, (error, _) => errors.add(error));
          expect(errors, isEmpty);
        });
      },
    );

    test('disposal while opening cleans up after $failures close failures', () {
      fakeAsync((clock) {
        final errors = <Object>[];
        runZonedGuarded(() {
          window
            ..opening = Completer<bool>()
            ..closeFailures = failures;
          final display = build()..start(enabled: true);
          var streamClosed = false;
          display.openFailures.listen(
            (_) {},
            onDone: () => streamClosed = true,
          );
          clock.flushMicrotasks();
          final first = display.close();
          final second = display.close();
          expect(identical(first, second), isTrue);
          var completed = 0;
          final closeErrors = <Object>[];
          for (final close in [first, second]) {
            unawaited(
              close.then(
                (_) => completed++,
                onError: (Object error) {
                  closeErrors.add(error);
                },
              ),
            );
          }
          clock.flushMicrotasks();
          expect(completed, 0);
          expect(closeErrors, isEmpty);
          window.opening!.complete(true);
          clock.flushMicrotasks();
          expect(window.closes, 2);
          expect(streamClosed, isTrue);
          expect(completed, failures == 1 ? 2 : 0);
          expect(closeErrors, hasLength(failures == 1 ? 0 : 2));
          expect(errors, isEmpty);
          expect(window.onWindowReady, isNull);
          expect(states.hasListener, isFalse);
          expect(window.frames, isEmpty);
          expect(window.readouts, isEmpty);
          clock.elapse(const Duration(seconds: 1));
          expect(clock.periodicTimerCount, 0);
          expect(clock.nonPeriodicTimerCount, 0);
          display.setEnabled(enabled: true);
          clock.flushMicrotasks();
          expect(window.opens, 1);
        }, (error, _) => errors.add(error));
        expect(errors, isEmpty);
      });
    });
  }

  test('a newer enable survives a failed close of the previous intent', () {
    fakeAsync((clock) {
      final errors = <Object>[];
      runZonedGuarded(() {
        final display = build()..start(enabled: true);
        clock.flushMicrotasks();
        final closing = Completer<void>();
        window.closing = closing;
        display.setEnabled(enabled: false);
        clock.flushMicrotasks();
        display.setEnabled(enabled: true);
        window.closing = null;
        closing.completeError(StateError('window enumeration failed'));
        clock.flushMicrotasks();
        expect(window.opens, 2);
        expect(window.frames, ['Track 1', 'Track 1']);
        expect(errors, isEmpty);
        unawaited(display.close());
        clock.flushMicrotasks();
      }, (error, _) => errors.add(error));
      expect(errors, isEmpty);
    });
  });

  test('an old failed frame does not replay after a new selection', () {
    fakeAsync((clock) {
      final failed = Completer<void>();
      window.failingFrame = failed;
      final display = build()..start(enabled: true);
      clock.flushMicrotasks();
      display.updateContext(_context(1));
      clock.elapse(const Duration(milliseconds: 40));
      expect(window.frames, ['Track 1', 'Track 2']);
      failed.completeError(StateError('Old delivery failed'));
      clock
        ..flushMicrotasks()
        ..elapse(const Duration(milliseconds: 100));
      expect(window.frames, ['Track 1', 'Track 2']);
      expect(window.readouts.last.selected!.channel, 1);
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

  test('a moving playhead sends frames at most once per frame interval, '
      'the last with the latest position', () {
    fakeAsync((clock) {
      final display = build()..start(enabled: true);
      clock.flushMicrotasks();
      expect(window.progresses, [0]);

      // Three polls inside one interval: the first waits for the gate, and
      // only the latest position goes out when it opens.
      for (final position in [0.1, 0.2, 0.3]) {
        when(() => repository.playhead)
            .thenReturn(Playhead(tracks: [position, 0]));
        playheads.add(Playhead(tracks: [position, 0]));
        clock.flushMicrotasks();
      }
      expect(window.progresses, [0]);
      clock.elapse(const Duration(milliseconds: 40));
      expect(window.progresses, [0, 0.3]);

      unawaited(display.close());
      clock.flushMicrotasks();
      expect(playheads.hasListener, isFalse);
    });
  });

  test("another track's playhead sends no frame", () {
    fakeAsync((clock) {
      final display = build()..start(enabled: true);
      clock.flushMicrotasks();
      expect(window.frames, ['Track 1']);

      // Track 2 plays; the selected track 1 stands still.
      for (final position in [0.1, 0.2, 0.3]) {
        playheads.add(Playhead(tracks: [0, position]));
        clock
          ..flushMicrotasks()
          ..elapse(const Duration(milliseconds: 40));
      }
      expect(window.frames, ['Track 1']);

      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

  test('the Track display dim reaches the second screen in its readout', () {
    fakeAsync((clock) {
      final display = build()..start(enabled: true);
      clock
        ..flushMicrotasks()
        ..elapse(const Duration(milliseconds: 40));
      expect(window.readouts.last.brightness, 1);

      display.updateContext(
        const WaveformDisplayContext(
          cursor: 0,
          name: 'Track 1',
          defaultName: true,
          mode: 'record',
          bank: 0,
          goodbye: ReadoutGoodbye.none,
          brightness: 0.3,
        ),
      );
      clock.elapse(const Duration(milliseconds: 40));
      expect(window.readouts.last.brightness, 0.3);
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

  test('a change in what a tempo change does reaches the readout (#1654)', () {
    fakeAsync((clock) {
      final display = build()..start(enabled: true);
      clock
        ..flushMicrotasks()
        ..elapse(const Duration(milliseconds: 40));
      expect(window.readouts.last.tempoFollow, ReadoutTempoFollow.free);
      final pushes = window.readouts.length;

      // Only the follow state moves: the tracks, tempo and grid stand still.
      when(() => repository.lastState).thenReturn(
        const LooperState(
          tracks: [Track(), Track(channel: 1)],
          tempoFollow: TempoFollowState.retimes,
        ),
      );
      clock.elapse(const Duration(milliseconds: 40));
      expect(window.readouts, hasLength(pushes + 1));
      expect(window.readouts.last.tempoFollow, ReadoutTempoFollow.retimes);
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

  test('every tempo follow state reaches the readout by its own name', () {
    fakeAsync((clock) {
      final display = build()..start(enabled: true);
      clock.flushMicrotasks();
      for (final follow in TempoFollowState.values) {
        when(() => repository.lastState).thenReturn(
          LooperState(
            tracks: const [Track(), Track(channel: 1)],
            tempoFollow: follow,
          ),
        );
        clock.elapse(const Duration(milliseconds: 40));
        expect(window.readouts.last.tempoFollow.name, follow.name);
      }
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

  test('every save step reaches the readout by its own name', () {
    fakeAsync((clock) {
      final display = build()..start(enabled: true);
      clock.flushMicrotasks();
      for (final step in PowerStep.values) {
        display.updateContext(
          WaveformDisplayContext(
            cursor: 0,
            name: 'Track 1',
            defaultName: true,
            mode: 'record',
            bank: 0,
            goodbye: ReadoutGoodbye.saving,
            savingStep: step,
          ),
        );
        clock.elapse(const Duration(milliseconds: 40));
        expect(window.readouts.last.savingStep?.name, step.name);
      }
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

  test("a recording take's count reaches the readout as it moves, and its "
      'frames carry no playhead (#1936)', () {
    fakeAsync((clock) {
      const recording = LooperState(
        status: EngineStatus(sampleRate: 1000),
        tracks: [
          Track(state: TrackState.recording, lengthFrames: 2000),
          Track(channel: 1),
        ],
      );
      when(() => repository.lastState).thenReturn(recording);
      when(() => repository.readTrackWaveform(0)).thenReturn(Float32List(0));
      when(() => repository.playhead).thenReturn(
        const Playhead(tracks: [0.5], captures: [TakeCapture(frames: 2000)]),
      );
      final display = build()..start(enabled: true);
      clock
        ..flushMicrotasks()
        ..elapse(const Duration(milliseconds: 40));
      expect(window.readouts.last.selected!.captureSeconds, 2);
      expect(window.progresses.last, 0);
      final pushes = window.readouts.length;

      // Only the take moves: one more second on the count.
      when(() => repository.playhead).thenReturn(
        const Playhead(tracks: [0.5], captures: [TakeCapture(frames: 3000)]),
      );
      clock.elapse(const Duration(milliseconds: 40));
      expect(window.readouts, hasLength(pushes + 1));
      expect(window.readouts.last.selected!.captureSeconds, 3);
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

  test('an external clock owning the tempo reaches the readout', () {
    when(() => repository.lastState).thenReturn(
      const LooperState(
        tracks: [Track()],
        transport: TransportState(
          tempoBpm: 120,
          tempoSource: TempoSource.external,
        ),
      ),
    );
    fakeAsync((clock) {
      final display = build()..start(enabled: true);
      clock
        ..flushMicrotasks()
        ..elapse(const Duration(milliseconds: 40));
      expect(window.readouts.last.clockOwnsTempo, isTrue);
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

  test('the loop settings and the dim reach the readout through the '
      'context', () {
    fakeAsync((clock) {
      final display = build()..start(enabled: true);
      clock
        ..flushMicrotasks()
        ..elapse(const Duration(milliseconds: 40));
      final pushes = window.readouts.length;

      const loop = ReadoutLoopSettings(
        lengthBars: 4,
        timing: RecordTiming.bar,
        ready: true,
      );
      display.updateContext(
        const WaveformDisplayContext(
          cursor: 0,
          name: 'Track 1',
          defaultName: true,
          mode: 'record',
          bank: 0,
          goodbye: ReadoutGoodbye.none,
          loop: loop,
        ),
      );
      clock.elapse(const Duration(milliseconds: 40));
      expect(window.readouts, hasLength(pushes + 1));
      expect(window.readouts.last.loop, loop);

      display.updateContext(
        const WaveformDisplayContext(
          cursor: 0,
          name: 'Track 1',
          defaultName: true,
          mode: 'record',
          bank: 0,
          goodbye: ReadoutGoodbye.none,
          loop: loop,
          dimmed: true,
        ),
      );
      clock.elapse(const Duration(milliseconds: 40));
      expect(window.readouts, hasLength(pushes + 2));
      expect(window.readouts.last.dimmed, isTrue);
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });
}
