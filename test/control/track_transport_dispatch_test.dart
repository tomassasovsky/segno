import 'dart:async';
import 'dart:io';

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
}

/// Starts, stops and mutes tracks the way the callback does, with the loop's
/// top and the tracks' ends reached by [top].
class _Engine extends FakeAudioEngine {
  final List<_Track> tracks = [
    for (var channel = 0; channel < 8; channel++)
      _Track()..recorded = channel < 3,
  ];
  le.LooperMode mode = le.LooperMode.multi;
  final played = <int>[];
  final recorded = <int>[];
  final _together = <int>{};

  void publish() => nextSnapshot = nextSnapshot.copyWith(
    sampleRate: 48000,
    masterLengthFrames: 96000,
    looperMode: mode,
    primaryTrack: 0,
    tracks: [
      for (final (channel, track) in tracks.indexed)
        if (track.recorded)
          TrackSnapshot(
            state: track.state,
            wait: track.wait,
            volume: 1,
            muted: laneMute[(channel, 0)] ?? false,
            lengthFrames: 96000,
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
      tracks[other].state = le.TrackState.playing;
    }
    _together.clear();
  }

  void _stop(int channel) => tracks[channel].state = le.TrackState.stopped;

  @override
  le.EngineResult play({int channel = 0, bool aligned = false}) {
    played.add(channel);
    final track = tracks[channel];
    if (track.wait != null) {
      track.wait = null;
    } else if (aligned && track.state == le.TrackState.stopped) {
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
    bool all = false,
  }) {
    final track = tracks[channel];
    if (track.wait != null || when == le.TrackStop.now) {
      if (track.wait != le.TrackWait.start) {
        _stop(channel);
        if (all || (mode == le.LooperMode.sync && channel == 0)) {
          for (final (other, track) in tracks.indexed) {
            if (!track.recorded) continue;
            if (other == channel || track.state == le.TrackState.playing) {
              _together.add(other);
            }
            track.state = le.TrackState.stopped;
          }
        }
      }
      track.wait = null;
    } else {
      track.wait = when == le.TrackStop.end
          ? le.TrackWait.end
          : le.TrackWait.fade;
    }
    return super.stopTrackWhen(
      when,
      channel: channel,
      fadeSeconds: fadeSeconds,
      all: all,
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
      expect(rig.engine.trackStops.single.all, isFalse);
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
      expect(rig.engine.trackStops.single.all, isTrue);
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
      // Not the whole rig, which would take track 1 along.
      expect(rig.engine.trackStops.last.all, isFalse);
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
      await stop();
      expect(rig.engine.trackStops.map((stop) => stop.all), [false, true]);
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
