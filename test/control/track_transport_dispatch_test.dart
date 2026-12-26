import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/track_transport_settings.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart'
    show NativeStorageIo, TrackSnapshot;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/test_log.dart';

/// One track as the callback holds it.
class _Track {
  le.TrackState state = le.TrackState.playing;
  le.TrackWait? wait;
  bool recorded = true;

  /// Whether a Record waits on it.
  bool pending = false;

  bool get runs =>
      state == le.TrackState.recording ||
      recorded &&
          (state == le.TrackState.playing ||
              state == le.TrackState.overdubbing);
}

/// Starts, stops and mutes tracks the way the callback does, with the loop's
/// top and the tracks' ends reached by [top].
class _Engine extends FakeAudioEngine {
  final List<_Track> tracks = [
    for (var channel = 0; channel < 8; channel++)
      _Track()..recorded = channel < 3,
  ];
  le.LooperMode mode = le.LooperMode.multi;

  /// The Song or Band section that waits to follow the one that sounds.
  int queued = -1;
  bool countingIn = false;
  final played = <int>[];
  final recorded = <int>[];
  final _together = <int>{};

  void publish() => nextSnapshot = nextSnapshot.copyWith(
    sampleRate: 48000,
    masterLengthFrames: 96000,
    looperMode: mode,
    primaryTrack: 0,
    songQueuedTrack: queued,
    countingIn: countingIn,
    tracks: [
      for (final (channel, track) in tracks.indexed)
        if (track.recorded || track.runs || track.pending)
          TrackSnapshot(
            state: track.recorded || track.runs
                ? track.state
                : le.TrackState.empty,
            wait: track.wait,
            pending: track.pending,
            volume: 1,
            muted: laneMute[(channel, 0)] ?? false,
            lengthFrames: track.recorded ? 96000 : 0,
            undoDepth: 0,
            rms: 0,
            peak: 0,
          )
        else
          const TrackSnapshot.empty(),
    ],
  );

  /// The loop starts over: every wait is over.
  void top() {
    for (final (channel, track) in tracks.indexed) {
      if (track.wait == null) continue;
      track.wait == le.TrackWait.start ? _start(channel) : _stop(channel);
      track.wait = null;
    }
  }

  void _start(int channel) {
    for (final other in {
      channel,
      if (_together.contains(channel)) ..._together,
    }) {
      tracks[other]
        ..recorded =
            true // a take that ends plays
        ..state = le.TrackState.playing;
    }
    _together.clear();
  }

  void _stop(int channel) => tracks[channel]
    ..recorded = true
    ..state = le.TrackState.stopped;

  bool _section(int channel) =>
      mode == le.LooperMode.song || mode == le.LooperMode.band && channel > 0;

  /// Stops the rig: every running track, and what waits to start.
  void _stopAll() {
    queued = -1;
    for (final (channel, track) in tracks.indexed) {
      if (track.runs) _stop(channel);
      track.wait = null;
    }
  }

  @override
  le.EngineResult stopRecordPark({required int channel, int following = 0}) {
    _stopAll();
    return super.stopRecordPark(channel: channel, following: following);
  }

  @override
  le.EngineResult stopRecordControl({required int channel}) {
    final track = tracks[channel]..pending = false;
    if (track.runs) {
      track
        ..recorded = true
        ..state = le.TrackState.playing;
    }
    return super.stopRecordControl(channel: channel);
  }

  @override
  le.EngineResult cancelArm({required int channel}) {
    if (queued == channel) queued = -1;
    tracks[channel].pending = false;
    return super.cancelArm(channel: channel);
  }

  @override
  le.EngineResult play({int channel = 0, bool aligned = false}) {
    played.add(channel);
    final track = tracks[channel];
    if (track.wait != null) {
      track.wait = null;
    } else if (_section(channel) && track.runs) {
      queued = -1; // calls off the request behind it
    } else if (_section(channel) &&
        tracks.indexed.any((other) => _section(other.$1) && other.$2.runs)) {
      queued = queued == channel ? -1 : channel;
    } else if (aligned &&
        mode != le.LooperMode.free &&
        mode != le.LooperMode.song &&
        track.state == le.TrackState.stopped) {
      if (_section(channel)) {
        for (final (other, track) in tracks.indexed) {
          if (_section(other)) track.wait = null; // the last one asked for
        }
      }
      track.wait = le.TrackWait.start;
    } else {
      _start(channel);
    }
    return super.play(channel: channel, aligned: aligned);
  }

  @override
  le.EngineResult stopTrack({int channel = 0}) {
    tracks[channel].wait = null;
    _stop(channel);
    return super.stopTrack(channel: channel);
  }

  @override
  le.EngineResult stopTrackWhen(
    le.TrackStop when, {
    int channel = 0,
    double fadeSeconds = 0,
    bool last = false,
  }) {
    final track = tracks[channel]..pending = false;
    if (channel == queued || _section(channel) && track.runs) queued = -1;
    if (track.wait == le.TrackWait.start) track.wait = null;
    if (track.runs) {
      final primary = mode == le.LooperMode.sync && channel == 0;
      if (when == le.TrackStop.now ||
          track.wait != null ||
          track.state == le.TrackState.recording) {
        if (last || primary) {
          for (final (other, track) in tracks.indexed) {
            if (track.runs) _together.add(other);
          }
          _stopAll();
        } else {
          _stop(channel);
          track.wait = null;
        }
      } else {
        track.wait = when == le.TrackStop.end
            ? le.TrackWait.end
            : le.TrackWait.fade;
      }
    }
    return super.stopTrackWhen(
      when,
      channel: channel,
      fadeSeconds: fadeSeconds,
      last: last,
    );
  }

  @override
  le.EngineResult record({int channel = 0}) {
    recorded.add(channel);
    return super.record(channel: channel);
  }
}

class _Rig {
  new() {
    engine.publish();
    looper = LooperRepository(engine: engine, ticker: ticks.stream)
      ..startEngine(const EngineConfig());
    settings = SettingsRepository(store: store);
    mix = testMixSettings(looper, settings: settings);
    persistence = FxChainPersistence(looper: looper);
    pedal = PedalRepository(link);
    transport = TrackTransportSettings(settings: settings);
    performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: engine,
      exportsRoot: () async => Directory.systemTemp.path,
    );
    fade = FadeSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
      blocked: () => false,
      sessionBlocked: () => false,
    );
    control = ControlCubit(
      sessions: SessionControls(),
      log: silentLog,
      looper: looper,
      pedal: pedal,
      settings: settings,
      performance: performance,
      mixSettings: mix,
      fxPersistence: persistence,
      fadeSettings: fade,
      ownedValues: OwnedValuePort(
        looper: looper,
        clickVolume: FakeClickVolumeControl(),
        clickMode: FakeClickModeControl(),
        recordStart: FakeRecordStartControl(),
        decay: FakeDecayControl(),
        oneShot: FakeOneShotControl(),
        recordLength: FakeRecordLengthControl(),
        recordTiming: FakeRecordTimingControl(),
        fade: fade,
      ),
      transport: transport,
      tunerSettings: TunerSettings(settings: settings),
    );
    link.hello();
  }

  final engine = _Engine();
  final store = FakeKeyValueStore();
  final ticks = StreamController<void>.broadcast();
  final link = FakePedalLink();
  late final LooperRepository looper;
  late final SettingsRepository settings;
  late final MixSettingsCoordinator mix;
  late final FxChainPersistence persistence;
  late final PedalRepository pedal;
  late final TrackTransportSettings transport;
  late final PerformanceRepository performance;
  late final FadeSettings fade;
  late final ControlCubit control;

  /// Lets the repository poll the published snapshot.
  Future<void> poll() async {
    engine.publish();
    ticks.add(null);
    await _pump();
  }

  Future<void> close() async {
    await control.close();
    await fade.close();
    await persistence.close();
    await mix.close();
    await transport.close();
    await pedal.dispose();
    performance.dispose();
    await looper.dispose();
    await ticks.close();
  }
}

Future<void> _pump([Duration duration = Duration.zero]) =>
    Future<void>.delayed(duration);

void main() {
  late _Rig rig;

  setUp(() async {
    rig = _Rig();
    await rig.poll();
  });
  tearDown(() => rig.close());

  Set<int> playing() => {
    for (final track in rig.looper.state.tracks)
      if (track.isRunning) track.channel,
  };
  TrackWait? wait(int channel) => rig.looper.state.tracks[channel].wait;
  bool muted(int channel) => rig.looper.trackMuted(channel);

  Future<void> recPlay() async {
    rig.control.recPlay();
    await rig.poll();
  }

  Future<void> stop() async {
    rig.control.stop();
    await rig.poll();
  }

  Future<void> top() async {
    rig.engine.top();
    await rig.poll();
  }

  /// Gives Clear [action] in Custom mode and presses it.
  Future<void> press(ControlAction action) async {
    await rig.control.setPedalSetup(
      const PedalSetup().withCustom(
        PedalButton.clear,
        bank: 0,
        pair: ControlGesturePair(press: action),
      ),
    );
    rig.control.setMode(InteractionMode.custom);
    final contact = Object();
    rig.control
      ..footCustomPressed(PedalButton.clear, contact)
      ..footCustomReleased(PedalButton.clear, contact);
    await _pump();
    await rig.poll();
  }

  group('STOP in Tracks mode', () {
    test('mutes by default, and REC/PLAY unmutes without a Play', () async {
      rig.control.selectTrack(1);
      await stop();
      expect(muted(1), isTrue);
      expect(playing(), {0, 1, 2});
      expect(rig.engine.trackStops, isEmpty);
      await recPlay();
      expect(muted(1), isFalse);
      expect(rig.engine.played, isEmpty);
    });

    test('Stop stops the track, and REC/PLAY plays it again', () async {
      await rig.transport.setStopInTracks(StopInTracks.stop);
      rig.control.selectTrack(1);
      await stop();
      expect(playing(), {0, 2});
      expect(muted(1), isFalse);
      await recPlay();
      expect(playing(), {0, 1, 2});
      expect(rig.engine.recorded, isEmpty);
      // It plays now, so the next press overdubs, as always.
      await recPlay();
      expect(rig.engine.recorded, [1]);
    });

    test('stopping the last track heard stops with the rig, and REC/PLAY '
        'brings back what stopped with it', () async {
      await rig.transport.setStopInTracks(StopInTracks.stop);
      rig.control.selectTrack(1);
      rig.looper.setMute(muted: true);
      rig.looper.setMute(muted: true, channel: 2);
      await rig.poll();
      await stop();
      expect(playing(), isEmpty);
      await recPlay();
      expect(playing(), {0, 1, 2});
    });

    test('stopping the primary in Sync stops everything, and REC/PLAY brings '
        'it all back but what was stopped alone', () async {
      rig.engine.mode = le.LooperMode.sync;
      await rig.poll();
      await rig.transport.setStopInTracks(StopInTracks.stop);
      rig.control.selectTrack(2);
      await stop();
      rig.control.selectTrack(0);
      await stop();
      expect(playing(), isEmpty);
      await recPlay();
      expect(playing(), {0, 1});
    });
  });

  group('Track start Aligned', () {
    setUp(() async {
      await rig.transport.setStopInTracks(StopInTracks.stop);
      await rig.transport.setStart(TrackStart.aligned);
      rig.control.selectTrack(1);
      await stop();
    });

    test('REC/PLAY waits for the top, then the track plays', () async {
      await recPlay();
      expect(rig.engine.alignedPlays, [1]);
      expect(wait(1), TrackWait.start);
      await top();
      expect(playing(), {0, 1, 2});
    });

    test('STOP, or REC/PLAY again, calls the wait off', () async {
      await recPlay();
      await stop();
      expect(wait(1), isNull);
      expect(playing(), {0, 2});
      await recPlay();
      await recPlay();
      expect(wait(1), isNull);
      await top();
      expect(playing(), {0, 2});
      expect(rig.engine.recorded, isEmpty);
    });

    test('unmuting stays at once and in place', () async {
      rig.control.selectTrack(0);
      rig.looper.setMute(muted: true);
      await rig.poll();
      await recPlay();
      expect(muted(0), isFalse);
      expect(rig.engine.alignedPlays, isEmpty);
    });
  });

  group('Track stop', () {
    setUp(() async {
      await rig.transport.setStopInTracks(StopInTracks.stop);
      rig.control.selectTrack(1);
    });

    test('End waits, and a second STOP stops now', () async {
      await rig.transport.setStop(TrackStop.end);
      await stop();
      expect(wait(1), TrackWait.end);
      expect(playing(), {0, 1, 2});
      await stop();
      expect(playing(), {0, 2});
    });

    test('a track played while the last one heard waits for its End plays '
        'on', () async {
      await stop(); // track 1 is the one to follow
      rig.looper.setMute(muted: true, channel: 2);
      rig.control.selectTrack(0);
      await rig.transport.setStop(TrackStop.end);
      await rig.transport.setStart(TrackStart.aligned);
      await rig.poll();
      await stop();
      rig.control.selectTrack(1);
      await recPlay();
      expect(wait(0), TrackWait.end);
      expect(wait(1), TrackWait.start);
      await top();
      expect(playing(), {1, 2});
    });

    test('a second STOP on the last track heard stops the rig', () async {
      rig.looper.setMute(muted: true);
      rig.looper.setMute(muted: true, channel: 2);
      await rig.transport.setStop(TrackStop.end);
      await rig.poll();
      await stop();
      expect(playing(), {0, 1, 2});
      await stop();
      expect(playing(), isEmpty);
    });

    test('a stop at once on the last track heard stops the rig while it '
        'overdubs too', () async {
      rig.looper.setMute(muted: true);
      rig.looper.setMute(muted: true, channel: 2);
      rig.engine.tracks[1].state = le.TrackState.overdubbing;
      await rig.poll();
      await stop();
      expect(playing(), isEmpty);
    });

    test('REC/PLAY calls a waiting stop off, without overdubbing', () async {
      await rig.transport.setStop(TrackStop.end);
      await stop();
      await recPlay();
      expect(wait(1), isNull);
      await top();
      expect(playing(), {0, 1, 2});
      expect(rig.engine.recorded, isEmpty);
    });

    test("Fade takes the track's Fade time", () async {
      await rig.fade.load();
      await rig.transport.setStop(TrackStop.fade);
      await stop();
      expect(rig.engine.trackStops.single.when, le.TrackStop.fade);
      expect(rig.engine.trackStops.single.fadeSeconds, greaterThan(0));
    });

    test('a Fade whose time is unknown stops now', () async {
      await rig.transport.setStop(TrackStop.fade);
      await stop();
      expect(rig.engine.trackStops.single.when, le.TrackStop.now);
      expect(playing(), {0, 2});
    });
  });

  group('assigned actions', () {
    const stopTrack = TrackOperationAction(
      operation: TrackOperation.stop,
      scope: FixedTrackScope(1),
    );
    const playTrack = TrackOperationAction(
      operation: TrackOperation.play,
      scope: FixedTrackScope(1),
    );

    test('Stop track and Play track work whatever STOP does', () async {
      await press(stopTrack);
      expect(playing(), {0, 2});
      await press(playTrack);
      expect(playing(), {0, 1, 2});
      final plays = rig.engine.played.length;
      await press(playTrack);
      expect(rig.engine.played, hasLength(plays));
    });

    test('Play track unmutes a muted track', () async {
      rig.looper.setMute(muted: true, channel: 1);
      await rig.poll();
      await press(playTrack);
      expect(muted(1), isFalse);
      expect(rig.engine.played, isEmpty);
    });

    test('an empty track refuses both', () async {
      for (final operation in [TrackOperation.stop, TrackOperation.play]) {
        final before = rig.control.state.assignedActionFailure;
        await press(
          TrackOperationAction(
            operation: operation,
            scope: const FixedTrackScope(5),
          ),
        );
        expect(rig.control.state.assignedActionFailure, before + 1);
      }
    });

    test('Stop track calls off a Record that waits on an empty track, on the '
        'grid or in a count-in', () async {
      rig.engine.tracks[5]
        ..recorded = false
        ..pending = true;
      await rig.poll();
      final failures = rig.control.state.assignedActionFailure;
      const stopEmpty = TrackOperationAction(
        operation: TrackOperation.stop,
        scope: FixedTrackScope(5),
      );
      await press(stopEmpty);
      expect(rig.engine.tracks[5].pending, isFalse);
      rig.engine.countingIn = true;
      await rig.poll();
      final stops = rig.engine.trackStops.length;
      await press(stopEmpty);
      expect(rig.engine.trackStops, hasLength(stops + 1));
      expect(rig.control.state.assignedActionFailure, failures);
    });

    test('Play all keeps the Band section that waits to start', () async {
      await rig.transport.setStart(TrackStart.aligned);
      rig.engine.mode = le.LooperMode.band;
      rig.engine.tracks[1].state = le.TrackState.stopped;
      rig.engine.tracks[2]
        ..state = le.TrackState.stopped
        ..wait = le.TrackWait.start;
      await rig.poll();
      await press(const CommandAction(ControlCommand.playAll));
      expect(wait(1), isNull);
      expect(wait(2), TrackWait.start);
    });

    test('Play all unmutes and starts every track with audio', () async {
      await rig.transport.setStart(TrackStart.aligned);
      rig.engine.tracks[0].state = le.TrackState.stopped;
      rig.engine.tracks[1].state = le.TrackState.stopped;
      rig.looper.setMute(muted: true, channel: 2);
      await rig.poll();
      const playAll = CommandAction(ControlCommand.playAll);
      await press(playAll);
      expect(muted(2), isFalse);
      expect(wait(0), TrackWait.start);
      expect(wait(1), TrackWait.start);
      // A second press does not call the starts off.
      await press(playAll);
      expect(wait(0), TrackWait.start);
      await top();
      expect(playing(), {0, 1, 2});
    });

    test('Play all brings back one section in Song, and the rhythm tracks '
        'and one section in Band', () async {
      for (final (mode, tracks) in [
        (le.LooperMode.song, 1),
        (le.LooperMode.band, 2),
      ]) {
        rig.engine.mode = mode;
        for (final track in rig.engine.tracks) {
          track.state = le.TrackState.stopped;
        }
        rig.engine.played.clear();
        await rig.poll();
        await press(const CommandAction(ControlCommand.playAll));
        expect(rig.engine.played, hasLength(tracks), reason: mode.name);
        expect(
          playing().where(rig.looper.state.isSection),
          hasLength(1),
          reason: mode.name,
        );
      }
    });
  });

  group('a press on one track, and another that waits', () {
    /// Track 0 plays, 1 waits to start, 2 is empty.
    Future<void> oneWaitsToStart({bool muted = false}) async {
      rig.engine.tracks[1]
        ..state = le.TrackState.stopped
        ..wait = le.TrackWait.start;
      rig.engine.tracks[2].recorded = false;
      if (muted) rig.looper.setMute(muted: true, channel: 1);
      await rig.poll();
    }

    test('STOP that mutes the last playing track keeps the waiting start, and '
        'the loop it waits for', () async {
      await oneWaitsToStart();
      await stop();
      expect(muted(0), isTrue);
      expect(playing(), {0});
      expect(wait(1), TrackWait.start);
    });

    test('muting the last playing track in Mute mode keeps it too', () async {
      await oneWaitsToStart();
      rig.control
        ..setMode(InteractionMode.mute)
        ..trackPressed(0);
      await rig.poll();
      expect(muted(0), isTrue);
      expect(playing(), {0});
      expect(wait(1), TrackWait.start);
    });

    test('a Mute mode press on a muted track that waits to start only unmutes '
        'it', () async {
      await oneWaitsToStart(muted: true);
      rig.control
        ..setMode(InteractionMode.mute)
        ..trackPressed(1);
      await rig.poll();
      expect(muted(1), isFalse);
      expect(wait(1), TrackWait.start);
    });

    test('a stop at once lets a track sound out its End or Fade', () async {
      await rig.transport.setStopInTracks(StopInTracks.stop);
      rig.engine.tracks[1].wait = le.TrackWait.fade;
      rig.engine.tracks[2].recorded = false;
      await rig.poll();
      await stop();
      expect(playing(), {1});
    });

    test('STOP on a track that does not run never stops the rig', () async {
      await rig.fade.load();
      await rig.transport.setStopInTracks(StopInTracks.stop);
      for (final when in TrackStop.values) {
        await rig.transport.setStop(when);
        rig.looper
          ..setMute(muted: true)
          ..setMute(muted: true, channel: 1);
        rig.engine.tracks[2].state = le.TrackState.stopped;
        await rig.poll();
        for (final channel in [2, 5]) {
          rig.control.selectTrack(channel);
          await stop();
          expect(playing(), {0, 1}, reason: when.name);
        }
      }
    });

    test('REC/PLAY in Mute mode brings back a track that is ending', () async {
      rig.engine.tracks[1].wait = le.TrackWait.end;
      await rig.poll();
      rig.control.setMode(InteractionMode.mute);
      await recPlay();
      expect(wait(1), isNull);
      await top();
      expect(playing(), {0, 1, 2});
    });
  });

  test(
    'holding REC/PLAY after a press that only plays undoes nothing',
    () async {
      await rig.transport.setStopInTracks(StopInTracks.stop);
      rig.control.selectTrack(1);
      await stop();
      expect(playing(), {0, 2});
      rig.link.press(PedalButton.recPlay, down: true);
      await pumpEventQueue();
      await rig.poll();
      expect(playing(), {0, 1, 2});
      await _pump(const Duration(milliseconds: 1500));
      rig.link.press(PedalButton.recPlay, down: false);
      await rig.poll();
      expect(rig.engine.undoCalls, 0);
      // The same Hold with STOP on Mute undoes: the press started a layer.
      await rig.transport.setStopInTracks(StopInTracks.mute);
      rig.link.press(PedalButton.recPlay, down: true);
      await _pump(const Duration(milliseconds: 1500));
      rig.link.press(PedalButton.recPlay, down: false);
      await rig.poll();
      expect(rig.engine.undoCalls, 1);
    },
  );

  test('the STOP light follows what STOP does', () async {
    bool lit() => rig.pedal.lastFrame!.isLit(PedalButton.stop);
    // Muted and running: Mute has nothing left to do, Stop does.
    rig.control.selectTrack(1);
    rig.looper.setMute(muted: true, channel: 1);
    await rig.poll();
    expect(lit(), isFalse);
    await rig.transport.setStopInTracks(StopInTracks.stop);
    await _pump();
    expect(lit(), isTrue);
    // Stopped and unmuted: the other way round.
    rig.looper.setMute(muted: false, channel: 1);
    rig.engine.tracks[1].state = le.TrackState.stopped;
    await rig.poll();
    expect(lit(), isFalse);
    await rig.transport.setStopInTracks(StopInTracks.mute);
    await _pump();
    expect(lit(), isTrue);
  });

  // A press on one track never stops, cancels or starts another. Two rules
  // stop the whole rig: stopping or muting a running track while nothing else
  // is in the mix, and stopping the primary at once in Sync. A Band section
  // that starts takes the place of another that waits to.
  test('random presses leave the other tracks as they are', () async {
    await rig.fade.load();
    final random = Random(201);
    T any<T>(List<T> values) => values[random.nextInt(values.length)];
    final engine = rig.engine;
    final wholeRig = <String>{};
    for (var run = 0; run < 3000; run++) {
      final mode = any(le.LooperMode.values);
      engine
        ..mode = mode
        ..queued = -1
        .._together.clear();
      await rig.transport.setStart(any(TrackStart.values));
      await rig.transport.setStop(any(TrackStop.values));
      await rig.transport.setStopInTracks(any(StopInTracks.values));
      final shared = mode != le.LooperMode.free && mode != le.LooperMode.song;
      var sounding = false; // one section sounds, or starts, at a time
      for (var channel = 0; channel < 3; channel++) {
        final track = engine.tracks[channel]
          ..recorded = random.nextInt(5) > 0
          ..pending = false
          ..state = le.TrackState.stopped
          ..wait = null;
        final section = engine._section(channel);
        if (!(section && sounding)) {
          switch (random.nextInt(8)) {
            case 0 || 1 when track.recorded:
              track.state = le.TrackState.playing;
            case 2 when track.recorded:
              track
                ..state = le.TrackState.playing
                ..wait = le.TrackWait.end;
            case 3 when track.recorded:
              track
                ..state = le.TrackState.playing
                ..wait = le.TrackWait.fade;
            case 4 when track.recorded && shared:
              track.wait = le.TrackWait.start;
            case 5 when track.recorded:
              track.state = le.TrackState.overdubbing;
            case 5:
              track.state = le.TrackState.recording;
            case 6:
              track.pending = true;
          }
          sounding = sounding || section && (track.runs || track.wait != null);
        }
        // A capture is never muted.
        final captures =
            track.state == le.TrackState.recording ||
            track.state == le.TrackState.overdubbing;
        rig.looper.setMute(
          muted: !captures && random.nextInt(3) == 0,
          channel: channel,
        );
      }
      final first = [
        0,
        1,
        2,
      ].where((c) => engine._section(c) && engine.tracks[c].runs).firstOrNull;
      if (first != null && random.nextBool()) {
        engine.queued =
            [0, 1, 2]
                .where(
                  (c) =>
                      engine._section(c) &&
                      engine.tracks[c].recorded &&
                      !engine.tracks[c].pending &&
                      !engine.tracks[c].runs,
                )
                .firstOrNull ??
            -1;
      }
      await rig.poll();

      List<Object?> read(int channel) => [
        engine.tracks[channel].state,
        engine.tracks[channel].wait,
        engine.tracks[channel].pending,
        muted(channel),
      ];
      final target = random.nextInt(3);
      final others = [
        for (var channel = 0; channel < 3; channel++)
          if (channel != target) channel,
      ];
      final before = [for (final channel in others) read(channel)];
      final was = read(target);
      final ran = engine.tracks[target].runs;
      final waited = engine.tracks[target].wait != null;
      final queued = engine.queued;
      bool goes(int channel) =>
          engine.tracks[channel].runs ||
          engine.tracks[channel].wait == le.TrackWait.start;
      final inMix = others.any((channel) => !muted(channel) && goes(channel));
      final moving = [0, 1, 2].any(goes);

      final action = any([
        'stop',
        'recPlay',
        'select',
        'mute',
        'play',
        'end',
        'playAll',
      ]);
      final reason =
          'run $run: $action on $target, $was, in ${mode.name}, '
          '${rig.transport.live}, others $before, queued $queued';
      switch (action) {
        case 'mute':
          // A press on a stopped rig only picks what REC/PLAY brings back.
          if (!moving) continue;
          rig.control
            ..setMode(InteractionMode.mute)
            ..trackPressed(target);
          await rig.poll();
        case 'play' || 'end':
          await press(
            TrackOperationAction(
              operation: action == 'play'
                  ? TrackOperation.play
                  : TrackOperation.stop,
              scope: FixedTrackScope(target),
            ),
          );
        case 'playAll':
          // Whatever plays, or was asked for, stays so.
          final going = [0, 1, 2].where(goes).toList();
          final section = going.where(engine._section).firstOrNull;
          // A muted section gives way to one that is not.
          if (section != null && muted(section)) continue;
          await press(const CommandAction(ControlCommand.playAll));
          expect(going.every(goes), isTrue, reason: reason);
          expect(engine.queued, queued, reason: reason);
          continue;
        case _:
          rig.control
            ..setMode(InteractionMode.record)
            ..selectTrack(target);
          if (action == 'stop') {
            await _pump();
            final empty =
                !engine.tracks[target].recorded &&
                !engine.tracks[target].runs &&
                !engine.tracks[target].pending;
            final lit = rig.pedal.lastFrame!.isLit(PedalButton.stop);
            await stop();
            // The light says whether the press does something. It stays dark
            // on an empty track, whose mute alone the press sets.
            final acted =
                '${read(target)}' != '$was' || engine.queued != queued;
            expect(lit, acted && !empty, reason: reason);
          }
          if (action == 'recPlay') await recPlay();
          if (action == 'select') {
            rig.control.trackPressed(target);
            await rig.poll();
          }
      }

      // One Band section starts: the last one asked for.
      final asked = {
        for (final channel in others)
          if (engine._section(channel) &&
              engine._section(target) &&
              engine.tracks[target].wait == le.TrackWait.start)
            channel,
      };
      for (final (index, channel) in others.indexed) {
        if (asked.contains(channel) && before[index][1] == le.TrackWait.start) {
          before[index][1] = null;
        }
      }

      final after = [for (final channel in others) read(channel)];
      if (action == 'stop' || action == 'end') {
        expect(engine.tracks[target].pending, isFalse, reason: reason);
      }
      final stops = {'stop', 'mute', 'end'}.contains(action) && ran;
      final primary =
          mode == le.LooperMode.sync &&
          target == 0 &&
          (action == 'end' ||
              action == 'stop' &&
                  (waited ||
                      rig.transport.live.stopInTracks == StopInTracks.stop));
      if (stops && (!inMix || primary) && !engine.tracks[target].runs) {
        wholeRig.add('${mode.name} $action');
        expect([0, 1, 2].any(goes), isFalse, reason: reason);
        continue;
      }
      expect(after, before, reason: reason);
      // A section that waits behind the target goes only with its stop, or
      // when a press takes back the target's own.
      if (queued >= 0 && queued != target && !waited && ran && !stops) {
        expect(engine.queued, queued, reason: reason);
      }
    }
    expect(wholeRig, hasLength(greaterThan(8)));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('STOP in Mute mode calls a waiting start off, and REC/PLAY asks for '
      'it again', () async {
    await rig.transport.setStart(TrackStart.aligned);
    rig.control.setMode(InteractionMode.mute);
    await stop();
    expect(playing(), isEmpty);
    await recPlay();
    expect({for (var c = 0; c < 3; c++) wait(c)}, {TrackWait.start});
    await stop();
    expect({for (var c = 0; c < 3; c++) wait(c)}, {null});
    await recPlay();
    await top();
    expect(playing(), {0, 1, 2});
  });
}
