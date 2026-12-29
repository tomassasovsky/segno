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

import '../../helpers/link_streams.dart';
import '../../helpers/test_log.dart';

class _Looper extends Mock implements LooperRepository;

class _Window with LinkStreams implements MainScreenLink {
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
  final highContrasts = <bool>[];

  @override
  void setHighContrast({required bool on}) => highContrasts.add(on);

  @override
  Future<bool> ping() async => false;

  @override
  Future<bool> showCalibrationArea(PanelInsets area) async => false;

  @override
  Future<bool> showCalibrationTarget(
    ({double x, double y})? target, {
    String label = '',
  }) async => false;

  @override
  Future<bool> open() async {
    opens++;
    return isOpen = await (opening?.future ?? Future.syncValue(true));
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

WaveformDisplayContext _context(int cursor, {bool highContrast = false}) =>
    WaveformDisplayContext(
      highContrast: highContrast,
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

  WaveformDisplayController build({WaveformDisplayContext? context}) =>
      WaveformDisplayController(
        log: silentLog,
        repository: repository,
        window: ReadoutRepository(link: window),
        context: context ?? _context(0),
      );

  test('High contrast is sent at the start and as it changes, with the '
      'readout off', () {
    fakeAsync((clock) {
      final display = build(context: _context(0, highContrast: true))
        ..start(enabled: false);
      clock.flushMicrotasks();
      display
        ..updateContext(_context(1, highContrast: true))
        ..updateContext(_context(1));
      expect(window.highContrasts, [true, false]);
      expect(window.readouts, isEmpty);
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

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
            expect(window.ready.hasListener, isFalse);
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
          expect(window.ready.hasListener, isFalse);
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

  test('the dim, the views and the tuner reach the readout through the '
      'context', () {
    fakeAsync((clock) {
      final display = build()..start(enabled: true);
      clock
        ..flushMicrotasks()
        ..elapse(const Duration(milliseconds: 40));
      final pushes = window.readouts.length;

      const views = ReadoutViews(
        shown: [ReadoutView.selectedTrack, ReadoutView.tracks],
        startsOn: ReadoutView.tracks,
      );
      const tuner = ReadoutTuner(note: 'A', octave: 4, cents: 2);
      display.updateContext(
        const WaveformDisplayContext(
          cursor: 0,
          name: 'Track 1',
          defaultName: true,
          mode: 'tuner',
          bank: 0,
          goodbye: ReadoutGoodbye.none,
          dimmed: true,
          views: views,
          tuner: tuner,
        ),
      );
      clock.elapse(const Duration(milliseconds: 40));
      expect(window.readouts, hasLength(pushes + 1));
      final readout = window.readouts.last;
      expect(readout.dimmed, isTrue);
      expect(readout.views, views);
      expect(readout.tuner, tuner);
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

  test('every track, the beat and the loop bar reach the readout, each '
      "track's place to the hundredth", () {
    when(() => repository.lastState).thenReturn(
      const LooperState(
        tracks: [
          Track(state: TrackState.playing),
          Track(channel: 1, muted: true),
        ],
        transport: TransportState(
          currentBeat: 3,
          loopBars: 4,
          loopBeats: 16,
          primaryTrack: 0,
        ),
      ),
    );
    when(() => repository.playhead)
        .thenReturn(const Playhead(loop: 0.6012, tracks: [0.6012, 0]));
    fakeAsync((clock) {
      final display = build(
        context: const WaveformDisplayContext(
          cursor: 0,
          name: 'Track 1',
          defaultName: true,
          mode: 'record',
          bank: 0,
          goodbye: ReadoutGoodbye.none,
          names: ['Gtr', 'Bass'],
          defaultNames: [false, false],
          views: ReadoutViews(
            shown: [
              ReadoutView.selectedTrack,
              ReadoutView.tracks,
              ReadoutView.time,
            ],
          ),
        ),
      )..start(enabled: true);
      clock
        ..flushMicrotasks()
        ..elapse(const Duration(milliseconds: 40));
      final readout = window.readouts.last;
      expect(readout.tracks.map((track) => track.name), ['Gtr', 'Bass']);
      expect(readout.tracks.first.state, 'playing');
      expect(readout.tracks.first.progress, 0.6);
      expect(readout.tracks.last.muted, isTrue);
      expect(readout.beat, 3);
      expect(readout.loopBar, 3);
      expect(readout.loopBars, 4);
      expect(readout.loopBeats, 16);
      expect(readout.song, isFalse);
      expect(readout.songNow, -1);
      expect(readout.songNext, -1);

      // A place that moves less than a hundredth sends nothing new.
      final pushes = window.readouts.length;
      when(() => repository.playhead)
          .thenReturn(const Playhead(loop: 0.6031, tracks: [0.6031, 0]));
      clock.elapse(const Duration(milliseconds: 40));
      expect(window.readouts, hasLength(pushes));
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

  test('with the selected track alone, the places and the beat stay off '
      'the wire, so a playing loop sends nothing new', () {
    when(() => repository.lastState).thenReturn(
      const LooperState(
        tracks: [Track(state: TrackState.playing)],
        transport: TransportState(currentBeat: 3, loopBars: 4, primaryTrack: 0),
      ),
    );
    when(() => repository.playhead).thenReturn(const Playhead(tracks: [0.6]));
    fakeAsync((clock) {
      final display = build()..start(enabled: true);
      clock
        ..flushMicrotasks()
        ..elapse(const Duration(milliseconds: 40));
      final readout = window.readouts.last;
      expect(readout.tracks.single.progress, 0);
      expect((readout.beat, readout.loopBar), (0, 0));
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

  test('the meters ride the wire only while Levels is on, named as '
      'given', () {
    when(() => repository.lastState)
        .thenReturn(const LooperState(tracks: [Track()]));
    when(() => repository.meters)
        .thenReturn(const MeterLevels(inputPeaks: [0.1, 1]));
    fakeAsync((clock) {
      final display = build()..start(enabled: true);
      clock
        ..flushMicrotasks()
        ..elapse(const Duration(milliseconds: 40));
      expect(window.readouts.last.levels, isNull);
      display.updateContext(
        const WaveformDisplayContext(
          cursor: 0,
          name: 'Track 1',
          defaultName: true,
          mode: 'record',
          bank: 0,
          goodbye: ReadoutGoodbye.none,
          views: ReadoutViews(
            shown: [ReadoutView.selectedTrack, ReadoutView.levels],
          ),
          inputNames: {0: 'Guitar'},
        ),
      );
      clock.elapse(const Duration(milliseconds: 40));
      final levels = window.readouts.last.levels!;
      expect([for (final m in levels.inputs) m.name], ['Guitar', '']);
      expect(levels.inputs[1].clip, isTrue);
      expect(levels.clipped, 'in:1');
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

  test('a count-in reaches the readout only while it counts', () {
    when(() => repository.lastState).thenReturn(
      const LooperState(
        tracks: [Track()],
        transport: TransportState(countInBeatsLeft: 2),
      ),
    );
    fakeAsync((clock) {
      final display = build()..start(enabled: true);
      clock
        ..flushMicrotasks()
        ..elapse(const Duration(milliseconds: 40));
      expect(window.readouts.last.countInBeatsLeft, 0);
      when(() => repository.lastState).thenReturn(
        const LooperState(
          tracks: [Track()],
          transport: TransportState(countingIn: true, countInBeatsLeft: 2),
        ),
      );
      clock.elapse(const Duration(milliseconds: 40));
      expect(window.readouts.last.countInBeatsLeft, 2);
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

  test("sends the selected track's wait and the beats it has left "
      '(SEG-201)', () {
    when(() => repository.playhead).thenReturn(const Playhead(loop: 0.75));
    when(() => repository.beatsToPassEnd(0)).thenReturn(5);
    for (final (state, wait, beats) in const [
      (TrackState.stopped, TrackWait.start, 2),
      (TrackState.playing, TrackWait.end, 5),
      (TrackState.playing, TrackWait.fade, 0),
    ]) {
      when(() => repository.lastState).thenReturn(
        LooperState(
          status: const EngineStatus(sampleRate: 1000),
          tracks: [Track(state: state, lengthFrames: 8000, wait: wait)],
          transport: const TransportState(
            tempoBpm: 120,
            masterLengthFrames: 8000,
            loopBeats: 8,
          ),
        ),
      );
      fakeAsync((clock) {
        final display = build()..start(enabled: true);
        clock
          ..flushMicrotasks()
          ..elapse(const Duration(milliseconds: 40));
        final readout = window.readouts.last;
        expect(readout.selected?.wait, wait.name);
        expect(readout.waitBeatsLeft, beats, reason: wait.name);
        unawaited(display.close());
        clock.flushMicrotasks();
      });
    }
  });

  test('a 7-beat loop sends its beats and the bar that plays', () {
    when(() => repository.lastState).thenReturn(
      const LooperState(
        status: EngineStatus(sampleRate: 1000),
        tracks: [Track(state: TrackState.playing, lengthFrames: 7000)],
        transport: TransportState(
          masterLengthFrames: 7000,
          loopBeats: 7,
          currentBeat: 2,
          looperMode: LooperMode.song,
        ),
      ),
    );
    fakeAsync((clock) {
      final display = build()
        ..start(enabled: true)
        ..updateContext(
          const WaveformDisplayContext(
            cursor: 0,
            name: 'Track 1',
            defaultName: true,
            mode: 'record',
            bank: 0,
            goodbye: ReadoutGoodbye.none,
            views: ReadoutViews(shown: [ReadoutView.time]),
          ),
        );
      // Beat 3 of the first bar, then of the short last one.
      for (final (beat, bar, left) in [(2.5, 1, 2), (6.5, 2, 1)]) {
        when(() => repository.playhead)
            .thenReturn(Playhead(loop: beat / 7, tracks: [beat / 7]));
        clock.elapse(const Duration(milliseconds: 40));
        final readout = window.readouts.last;
        expect((readout.loopBar, readout.beat), (bar, 2));
        expect((readout.loopBars, readout.loopBeats), (0, 7));
        expect((readout.tracks.single.bars, readout.selected!.beats), (0, 7));
        expect(readout.songBarsLeft, left);
      }
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });

  test('Song mode sends the section that sounds, the one queued, and the '
      'bars and beats left', () {
    when(() => repository.lastState).thenReturn(
      const LooperState(
        status: EngineStatus(sampleRate: 1000),
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 8000),
          Track(channel: 1, state: TrackState.stopped, lengthFrames: 4000),
        ],
        transport: TransportState(
          masterLengthFrames: 8000,
          loopBars: 4,
          looperMode: LooperMode.song,
          songQueuedTrack: 1,
        ),
      ),
    );
    when(() => repository.playhead)
        .thenReturn(const Playhead(tracks: [0.8, 0]));
    fakeAsync((clock) {
      final display = build()..start(enabled: true);
      clock
        ..flushMicrotasks()
        ..elapse(const Duration(milliseconds: 40));
      final readout = window.readouts.last;
      expect(readout.song, isTrue);
      expect(readout.songNow, 0);
      expect(readout.songNext, 1);
      // Four bars of 4/4: bar 4 of 4 plays, a bar left, and 0.2 of sixteen
      // beats is 3.2, so 4 to count.
      expect(readout.tracks.first.bars, 4);
      expect(readout.songBarsLeft, 1);
      expect(readout.songBeatsLeft, 4);
      unawaited(display.close());
      clock.flushMicrotasks();
    });
  });
}
