@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' show PumpedNativeEngine;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/fake_click_mode_control.dart';
import '../helpers/fake_click_volume_control.dart';
import '../helpers/fake_decay_control.dart';
import '../helpers/fake_one_shot_control.dart';
import '../helpers/fake_record_length_control.dart';
import '../helpers/fake_record_start_control.dart';
import '../helpers/fake_record_timing_control.dart';
import '../helpers/fake_storage_io.dart';
import '../helpers/test_fade_settings.dart';
import '../helpers/test_log.dart';
import '../helpers/test_mix_settings.dart';

const _loop = 2048;

/// `ControlCubit.resumeAll` over the real engine and repository: what is
/// heard is read from the audio the engine played, not from its state.
class _Rig {
  new() {
    repository = LooperRepository(engine: engine, ticker: _ticks.stream)
      ..startEngine(
        const EngineConfig(
          sampleRate: 48000,
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 96000,
        ),
      );
    final settings = SettingsRepository(store: FakeKeyValueStore());
    final fade = testFadeSettings();
    _performance = PerformanceRepository(
      bootId: () => '',
      storageIo: FakeStorageIo.new,
      guards: GuardRegistry(),
      engine: engine,
      exportsRoot: () async => '.',
    );
    control = ControlCubit(
      sessions: SessionControls(),
      log: silentLog,
      fxPersistence: FxChainPersistence(looper: repository),
      looper: repository,
      mixSettings: testMixSettings(repository),
      pedal: PedalRepository(FakePedalLink()),
      settings: settings,
      performance: _performance,
      fadeSettings: fade,
      ownedValues: OwnedValuePort(
        looper: repository,
        clickVolume: FakeClickVolumeControl(),
        clickMode: FakeClickModeControl(),
        recordStart: FakeRecordStartControl(),
        decay: FakeDecayControl(),
        oneShot: FakeOneShotControl(),
        recordLength: FakeRecordLengthControl(),
        recordTiming: FakeRecordTimingControl(),
        fade: fade,
      ),
      tunerSettings: TunerSettings(settings: settings),
      takeLocked: () => takeLocked,
    );
  }

  final engine = PumpedNativeEngine();
  final _ticks = StreamController<void>.broadcast(sync: true);
  late final LooperRepository repository;
  late final PerformanceRepository _performance;
  late final ControlCubit control;
  bool takeLocked = false;

  List<Track> get tracks => repository.state.tracks;

  Future<void> step({int frames = 64, double input = 0}) async {
    engine.pump(frames: frames, input: input);
    _ticks.add(null);
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> _until(
    bool Function() done, {
    required String what,
    double input = 0,
  }) async {
    for (var i = 0; i < 4000 && !done(); i++) {
      await step(input: input);
    }
    expect(done(), isTrue, reason: what);
  }

  Future<void> mode(LooperMode mode) async {
    expect(repository.setLooperMode(mode), EngineResult.ok);
    await _until(
      () => repository.state.transport.looperMode == mode,
      what: '$mode',
    );
    if (mode != LooperMode.band) return;
    expect(repository.setRhythmTracks({0}), EngineResult.ok);
    await _until(
      () => repository.state.transport.rhythmTracks.contains(0),
      what: 'the rhythm track',
    );
  }

  /// Records [channel] at a level of its own, so [heard] can tell it apart.
  Future<void> record(int channel) async {
    final input = 0.1 * (1 << channel);
    expect(repository.record(channel: channel), EngineResult.ok);
    await _until(
      () => tracks[channel].state == TrackState.recording,
      input: input,
      what: 'recording $channel',
    );
    for (var frames = 0; frames < _loop; frames += 64) {
      await step(input: input);
    }
    expect(repository.record(channel: channel), EngineResult.ok);
    await _until(
      () => tracks[channel].state == TrackState.playing,
      input: input,
      what: 'closing $channel',
    );
  }

  Future<void> settle() async {
    for (var i = 0; i < 4; i++) {
      await step();
    }
  }

  /// The channels in the audio of the next loop.
  Future<Set<int>> heard() async {
    // Past every mute ramp and declick first.
    for (var i = 0; i < 3; i++) {
      await step(frames: _loop);
    }
    final out = Float32List(_loop);
    engine.pump(frames: _loop, output: out);
    final middle = out.map((sample) => sample.abs()).toList()..sort();
    final sum = (middle[_loop ~/ 2] / 0.1).round();
    return {
      for (var channel = 0; channel < 3; channel++)
        if (sum & (1 << channel) != 0) channel,
    };
  }

  Set<int> get running => {
    for (final track in tracks)
      if (track.isRunning) track.channel,
  };

  /// The pedal's Stop in Record mode on [channel].
  Future<void> footStop(int channel) async {
    expect(control.state.mode, InteractionMode.record);
    control
      ..selectTrack(channel)
      ..stop();
    await settle();
  }

  Future<void> stopAll() async {
    control.parkAll();
    await settle();
    expect(running, isEmpty);
  }

  Future<void> play() async {
    control.resumeAll();
    await settle();
  }

  Future<void> mute(int channel, {required bool muted}) async {
    expect(repository.setMute(channel: channel, muted: muted), EngineResult.ok);
    await settle();
  }

  Future<void> dispose() async {
    await control.close();
    _performance.dispose();
    await repository.dispose();
    await _ticks.close();
  }
}

void main() {
  group('$ControlCubit resumeAll', () {
    late _Rig rig;

    setUp(() async {
      rig = _Rig();
      await rig.settle();
    });
    tearDown(() => rig.dispose());

    // Song and Band play one section, so the track that comes back beside
    // the first is the rhythm track in Band and none in Song.
    for (final (mode, all) in [
      (LooperMode.multi, {0, 1}),
      (LooperMode.sync, {0, 1}),
      (LooperMode.free, {0, 1}),
      (LooperMode.band, {0, 1}),
      (LooperMode.song, {1}),
    ]) {
      group('in ${mode.name}', () {
        setUp(() async {
          await rig.mode(mode);
          await rig.record(0);
          await rig.record(1);
          expect(await rig.heard(), all);
        });

        Future<void> footStopAll() async {
          if (mode != LooperMode.song) await rig.footStop(0);
          await rig.footStop(1);
          expect(rig.running, isEmpty);
        }

        test('is heard after a foot Stop', () async {
          await footStopAll();
          await rig.play();
          expect(await rig.heard(), all);
        });

        test('is heard after a Stop from the app', () async {
          await rig.stopAll();
          await rig.play();
          expect(await rig.heard(), all);
        });

        test('keeps a track muted that was muted before a foot Stop', () async {
          await rig.mute(1, muted: true);
          await rig.footStop(mode == LooperMode.song ? 1 : 0);
          if (rig.running.isNotEmpty) await rig.stopAll();
          await rig.play();
          expect(rig.running, all);
          expect(await rig.heard(), {...all}..remove(1));
        });

        test('keeps a track muted that was muted after a Stop', () async {
          await rig.stopAll();
          await rig.mute(1, muted: true);
          await rig.play();
          expect(rig.running, all);
          expect(await rig.heard(), {...all}..remove(1));
        });

        test('keeps that mute when the console enters Mute mode '
            'before Play', () async {
          await rig.stopAll();
          await rig.mute(1, muted: true);
          rig.control.setMode(InteractionMode.mute);
          await rig.play();
          expect(rig.running, all);
          expect(await rig.heard(), {...all}..remove(1));
        });

        test('runs everything silent when all tracks are muted', () async {
          await rig.mute(0, muted: true);
          await rig.mute(1, muted: true);
          await rig.stopAll();
          await rig.play();
          expect(rig.running, all);
          expect(await rig.heard(), isEmpty);
        });

        test('does nothing while takes are locked', () async {
          await rig.stopAll();
          rig.takeLocked = true;
          await rig.play();
          expect(rig.running, isEmpty);
          rig.takeLocked = false;
          await rig.play();
          expect(rig.running, all);
        });

        test('a second Play changes nothing', () async {
          await rig.stopAll();
          rig.control.resumeAll();
          // Not polled yet: the second Play reads the engine itself.
          rig.engine.pump(frames: 0);
          rig.control.resumeAll();
          await rig.settle();
          expect(rig.running, all);
          expect(await rig.heard(), all);
        });

        test('leaves a count-in and the Play waiting for it alone', () async {
          await rig.stopAll();
          // Free and Song take no tempo from their loops, and a count-in
          // needs one.
          expect(rig.repository.setTempo(120), EngineResult.ok);
          expect(
            rig.repository.setRecordStartSettings(
              countInBars: 1,
              soundStart: false,
              editKind: RecordStartEditKind.restore,
            ),
            EngineResult.ok,
          );
          await rig.settle();
          // A take counts in, and the pedal's Play on a track joins it.
          expect(rig.repository.record(channel: 2), EngineResult.ok);
          await rig.settle();
          expect(rig.repository.play(channel: 1), EngineResult.ok);
          await rig.settle();
          expect(rig.repository.state.transport.countingIn, isTrue);
          final launches = [for (final t in rig.tracks) t.pendingLaunch];
          expect(launches[1], PendingLaunchAction.play);

          await rig.play();
          await rig.play();
          expect(rig.repository.state.transport.countingIn, isTrue);
          expect([for (final t in rig.tracks) t.pendingLaunch], launches);
          expect(rig.running, isEmpty);
        });
      });
    }

    test('changes nothing while the loop runs', () async {
      await rig.record(0);
      await rig.record(1);
      await rig.mute(1, muted: true);
      await rig.play();
      expect(rig.running, {0, 1});
      expect(await rig.heard(), {0});
    });

    test(
      'waits for Play with a track muted and unmuted after foot Stops',
      () async {
        await rig.record(0);
        await rig.record(1);
        await rig.footStop(1);
        await rig.footStop(0);
        await rig.mute(1, muted: true);
        await rig.mute(1, muted: false);
        expect(rig.running, isEmpty);
        expect(await rig.heard(), isEmpty);
        await rig.play();
        expect(await rig.heard(), {0, 1});
      },
    );

    test('plays a track unmuted after the Stop that left it out', () async {
      await rig.record(0);
      await rig.record(1);
      await rig.mute(1, muted: true);
      await rig.stopAll();
      expect(rig.control.state.parkedResume, {0});
      await rig.mute(1, muted: false);
      await rig.play();
      expect(await rig.heard(), {0, 1});
    });

    test('in Mute mode silences the track the player deselected', () async {
      await rig.record(0);
      await rig.record(1);
      rig.control.setMode(InteractionMode.mute);
      await rig.stopAll();
      rig.control.trackPressed(1);
      expect(rig.control.state.parkedResume, {0});
      await rig.play();
      expect(rig.running, {0, 1});
      expect(await rig.heard(), {0});
    });

    group('in a mode opened from a stopped Mute', () {
      setUp(() async {
        await rig.record(0);
        await rig.record(1);
        rig.control.setMode(InteractionMode.mute);
        await rig.stopAll();
      });

      test('silences the track the player deselected', () async {
        rig.control
          ..trackPressed(1)
          ..setMode(InteractionMode.mixer);
        expect(rig.control.state.parkedResume, isEmpty);
        await rig.play();
        expect(rig.running, {0, 1});
        expect(await rig.heard(), {0});
      });

      test('plays a deselected track unmuted since', () async {
        rig.control
          ..trackPressed(1)
          ..setMode(InteractionMode.mixer);
        await rig.mute(1, muted: true);
        await rig.mute(1, muted: false);
        await rig.play();
        expect(await rig.heard(), {0, 1});
      });

      test('plays a take that comes back after its Clear', () async {
        rig.control.setMode(InteractionMode.mixer);
        expect(rig.repository.clear(channel: 1), EngineResult.ok);
        await rig.settle();
        expect(rig.tracks[1].hasContent, isFalse);
        expect(rig.repository.undo(channel: 1), EngineResult.ok);
        await rig.settle();
        expect(rig.tracks[1].hasContent, isTrue);
        expect(rig.running, isEmpty);
        await rig.play();
        expect(await rig.heard(), {0, 1});
      });

      test('keeps the deselected track out when the chosen one comes back '
          'after its Clear', () async {
        rig.control
          ..trackPressed(1)
          ..setMode(InteractionMode.mixer);
        expect(rig.repository.clear(), EngineResult.ok);
        await rig.settle();
        expect(rig.repository.undo(), EngineResult.ok);
        await rig.settle();
        await rig.play();
        expect(await rig.heard(), {0});
      });

      test('plays every track left when the chosen one is cleared', () async {
        rig.control
          ..trackPressed(1)
          ..setMode(InteractionMode.mixer);
        expect(rig.repository.clear(), EngineResult.ok);
        await rig.settle();
        await rig.play();
        expect(await rig.heard(), {1});
      });
    });

    test('in Band brings back the section a foot Stop muted, not another '
        'that is not muted', () async {
      await rig.mode(LooperMode.band);
      await rig.record(0);
      await rig.record(1);
      await rig.record(2);
      await rig.footStop(0);
      await rig.footStop(2);
      expect(rig.running, isEmpty);
      expect(rig.tracks[1].muted, isFalse);
      await rig.play();
      expect(await rig.heard(), {0, 2});
    });

    test('in Song starts the section selected after a foot Stop', () async {
      await rig.mode(LooperMode.song);
      await rig.record(0);
      await rig.record(1);
      await rig.footStop(1);
      rig.control.selectTrack(0);
      await rig.play();
      expect(await rig.heard(), {0});
    });

    test('in Song queues nothing behind a section being recorded', () async {
      await rig.mode(LooperMode.song);
      await rig.record(0);
      await rig.stopAll();
      expect(rig.repository.record(channel: 1), EngineResult.ok);
      await rig.settle();
      expect(rig.tracks[1].state, TrackState.recording);
      await rig.play();
      expect(rig.repository.state.songWaitingSection, isNull);
      expect(rig.running, isEmpty);
    });
  });
}
