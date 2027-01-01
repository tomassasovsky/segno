import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/audio_bootstrap.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/settings_mix_persistence.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/playback_settings.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/settings_owners.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/session/application/session_settings_coordinator.dart';
import 'package:segno/session/session.dart';
import 'package:segno_engine/segno_engine.dart'
    show NativeStorageIo, PumpedNativeEngine;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/testing.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:storage_repository/testing.dart';

import '../helpers/fake_storage_io.dart';
import '../helpers/test_log.dart';

class _NamedEngine extends PumpedNativeEngine {
  bool _started = false;

  int? room;

  @override
  int? sessionRoom({bool loops = false}) => room;

  @override
  le.EngineResult start(le.EngineConfig config) {
    _started = true;
    return super.start(config);
  }

  // The console keeps the input setup by interface name.
  @override
  String get deviceName => _started ? 'open test rig' : '';
}

/// Runs [whileReading] once, as a session has been read.
class _Sessions extends SessionRepository {
  new({
    required super.guards,
    required super.engine,
    required super.sessionsRoot,
    required super.syncDirectory,
  });

  Future<void> Function()? whileReading;

  @override
  Future<OpenedSession> open(
    String directory, {
    FutureOr<SessionSettings> Function()? liveSettings,
    bool withoutTracks = false,
  }) async {
    final opened = await super.open(
      directory,
      liveSettings: liveSettings,
      withoutTracks: withoutTracks,
    );
    final play = whileReading;
    whileReading = null;
    await play?.call();
    return opened;
  }
}

class _MockPedalRepository extends Mock implements PedalRepository;

/// Open's preservation (plan D7, D8) through a real [SessionCubit] on the
/// real engine, with the real fingerprint: nothing stubbed between the
/// press and the bundle on disk (Part 4 review, findings 1 to 3).
void main() {
  group('Open on the real engine', () {
    late _NamedEngine engine;
    late GuardRegistry guards;
    late LooperRepository looper;
    late TempoSettings tempo;
    late PlaybackSettings playback;
    late RecordSettings record;
    late RecordTimingSettings timing;
    late FxChainPersistence projection;
    late SessionCubit session;
    late _Sessions sessions;
    late PerformanceRepository performance;
    late MixSettingsCoordinator mix;
    late SettingsRepository settings;
    late Directory directory;
    late Timer pump;

    Future<SessionId> idOf(String name) async =>
        (await sessions.listSessions()).singleWhere((s) => s.name == name).id;

    /// Records a 256-frame take of [level] on [channel] and leaves it
    /// playing.
    void take(int channel, double level) {
      expect(looper.record(channel: channel), EngineResult.ok);
      engine.pump(frames: 256, input: level);
      expect(looper.record(channel: channel), EngineResult.ok);
      engine.pump();
    }

    setUp(() async {
      engine = _NamedEngine();
      guards = GuardRegistry();
      looper = LooperRepository(engine: engine);
      expect(
        looper.startEngine(
          const EngineConfig(
            sampleRate: 48000,
            inputChannels: 4,
            outputChannels: 2,
            maxLoopFrames: 8192,
          ),
        ),
        EngineResult.ok,
      );
      pump = Timer.periodic(
        const Duration(milliseconds: 1),
        (_) => engine.pump(frames: 64),
      );
      directory = Directory.systemTemp.createTempSync('segno-open-engine-');
      settings = SettingsRepository(store: FakeKeyValueStore());
      tempo = TempoSettings(
        log: silentLog,
        repository: looper,
        settings: settings,
      );
      await tempo.load();
      expect((await tempo.recordStartControl.setCountInBars(0)).isOk, isTrue);
      playback = PlaybackSettings(
        log: silentLog,
        repository: looper,
        settings: settings,
      );
      await playback.load();
      record = RecordSettings(
        log: silentLog,
        repository: looper,
        settings: settings,
      );
      await record.load();
      timing = RecordTimingSettings(
        log: silentLog,
        repository: looper,
        settings: settings,
      );
      await timing.load();
      final fade = FadeSettings(
        log: silentLog,
        repository: looper,
        settings: settings,
        blocked: () => false,
        sessionBlocked: () => false,
      );
      await fade.load();
      addTearDown(fade.close);
      projection = FxChainPersistence(looper: looper);
      mix = MixSettingsCoordinator(
        log: silentLog,
        repository: looper,
        persistence: SettingsMixPersistence(settings),
        device: () => looper.state.status.deviceName,
      );
      sessions = _Sessions(
        guards: guards,
        engine: engine,
        sessionsRoot: () async => directory.path,
        syncDirectory: (_) {},
      );
      performance = PerformanceRepository(
        bootId: () => '',
        storageIo: NativeStorageIo.new,
        guards: guards,
        engine: engine,
        exportsRoot: () async => directory.path,
      );
      session = SessionCubit(
        controls: SessionControls(),
        log: silentLog,
        guards: guards,
        settings: settings,
        repository: sessions,
        looper: looper,
        performance: performance,
        mixSettings: mix,
        mixPersistence: SettingsMixPersistence(settings),
        fxPersistence: projection,
        captureSettings: SessionSettingsCoordinator(
          fade: fade,
          looper: looper,
          mix: mix,
          fx: projection,
          owners: SettingsOwners([
            ...tempo.owners,
            ...playback.owners,
            ...record.owners,
            ...timing.owners,
            ...fade.owners,
          ]),
          tempo: tempo,
          playback: playback,
          record: record,
          timing: timing,
        ),
      );
      take(0, .5);
    });

    tearDown(() async {
      SessionRepository.debugOnSaveWrite = null;
      await session.close();
      await timing.close();
      await record.close();
      await playback.close();
      await tempo.close();
      await mix.close();
      await projection.close();
      performance.dispose();
      pump.cancel();
      await looper.dispose();
      directory.deleteSync(recursive: true);
    });

    Float32List track(int channel) => engine.exportTrack(channel);

    group('the console keeps its trims and pairs (SEG-204)', () {
      /// Lets the looper read what the engine did: a pair is locked while the
      /// last state it read is recording.
      setUp(() => Future<void>.delayed(const Duration(milliseconds: 20)));

      /// One pass of the loop as the outputs play it, from its start.
      Future<Float32List> played() async {
        pump.cancel();
        expect(looper.stopTrack(), EngineResult.ok);
        engine.pump();
        expect(looper.play(), EngineResult.ok);
        final output = Float32List(2048);
        engine.pump(frames: 1024, output: output);
        return output;
      }

      Future<void> recordPair() async {
        expect((await mix.setInputPair(input: 0, paired: true)).isOk, isTrue);
        expect((await mix.setPairBalance(input: 0, balance: .5)).isOk, isTrue);
        take(1, .25);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(looper.state.tracks[1].lanes, hasLength(2));
      }

      test('opening a session brings back the monitors, not the trims or '
          'pairs', () async {
        expect((await mix.setInputTrimDb(input: 0, db: -6)).isOk, isTrue);
        expect((await mix.setInputPan(input: 2, pan: -.5)).isOk, isTrue);
        expect((await mix.setMonitorVolume(input: 2, volume: .3)).isOk, isTrue);
        await session.saveAs('A');
        expect((await mix.setInputTrimDb(input: 0, db: 3)).isOk, isTrue);
        expect((await mix.setInputPair(input: 0, paired: true)).isOk, isTrue);
        expect((await mix.setInputPan(input: 2, pan: .75)).isOk, isTrue);
        expect((await mix.setMonitorVolume(input: 2, volume: .9)).isOk, isTrue);

        await session.saveAs('B');
        await session.open(await idOf('A'));

        expect(session.state.status, SessionStatus.success);
        final console = InputSetup(
          trimDb: const {0: 3},
          pan: const {2: -.5},
          pairs: const {0: 0},
        );
        expect(looper.inputSetup, console);
        expect(looper.mixSettingsSnapshot.monitorLevels[2], closeTo(.3, 1e-6));

        // And they are what the next start brings back.
        await settings.saveAudioConfig(
          const StoredAudioConfig(
            sampleRate: 48000,
            bufferFrames: 128,
            inputChannels: 4,
            outputChannels: 2,
          ),
        );
        final nextEngine = _NamedEngine();
        final next = LooperRepository(engine: nextEngine);
        final nextPump = Timer.periodic(
          const Duration(milliseconds: 1),
          (_) => nextEngine.pump(frames: 64),
        );
        final nextMix = MixSettingsCoordinator(
          log: silentLog,
          repository: next,
          persistence: SettingsMixPersistence(settings),
          device: () => next.state.status.deviceName,
        );
        addTearDown(() async {
          await nextMix.close();
          nextPump.cancel();
          await next.dispose();
        });
        final started = await tryAutoStartEngine(
          repository: next,
          settings: settings,
          mixSettings: nextMix,
        );
        expect(started.started, isTrue);
        expect(next.inputSetup, console);
      });

      test('New session keeps them', () async {
        expect((await mix.setInputTrimDb(input: 0, db: 3)).isOk, isTrue);
        expect((await mix.setInputPair(input: 2, paired: true)).isOk, isTrue);
        await session.newLoop();
        expect(session.state.status, SessionStatus.success);
        expect(looper.inputSetup.trimDb, {0: 3});
        expect(looper.inputSetup.pairs.keys, [2]);
      });

      test('a trim is not a change to the session', () async {
        await session.saveAs('A');
        expect((await mix.setInputTrimDb(input: 0, db: 3)).isOk, isTrue);
        session.checkUnsavedChanges();
        expect(session.state.unsavedChanges, isFalse);
      });

      test('takes recorded from a pair play the same without it, and its '
          'inputs record as two', () async {
        await recordPair();
        await session.saveAs('Paired');
        expect((await mix.setInputPair(input: 0, paired: false)).isOk, isTrue);
        await session.saveAs('Other');

        await session.open(await idOf('Paired'));
        expect(session.state.status, SessionStatus.success);
        expect(looper.inputSetup.pairs, isEmpty);
        final lanes = looper.state.tracks[1].lanes;
        expect(lanes.map((l) => l.imagePan), [-1, 1]);
        expect(lanes.first.balance, closeTo(.7071, 1e-3));
        final mix12 = looper.mixSettingsSnapshot;
        expect(mix12.laneInputs[(1, 0)] ?? 0, 0);
        expect(mix12.laneInputs[(1, 1)] ?? 1, 1);
        expect(looper.allMonitors()[0]?.pan ?? 0, 0);
        final unpaired = await played();
        expect(unpaired.any((sample) => sample != 0), isTrue);

        // With the pair, for comparison.
        pump = Timer.periodic(
          const Duration(milliseconds: 1),
          (_) => engine.pump(frames: 64),
        );
        expect((await mix.setInputPair(input: 0, paired: true)).isOk, isTrue);
        await session.open(await idOf('Other'));
        await session.open(await idOf('Paired'));
        expect(looper.inputSetup.pairs.keys, [0]);
        expect(await played(), unpaired);
      });

      test('a track with a take from one side of what is now a pair stays as '
          'it was, and records both once it is cleared', () async {
        expect((await mix.setTrackOutput(channel: 0, mask: 2)).isOk, isTrue);
        await session.saveAs('Mono');
        final recorded = track(0);
        expect((await mix.setInputPair(input: 0, paired: true)).isOk, isTrue);

        await session.saveAs('Stereo');
        await session.open(await idOf('Mono'));

        expect(session.state.status, SessionStatus.success);
        expect(track(0), recorded);
        expect(looper.state.tracks[0].lanes.single.imagePan, 0);
        expect(looper.laneCount(0), 1);
        // The empty tracks follow the pair.
        expect(looper.laneCount(1), 2);
        // Other edits go on.
        expect((await mix.setInputTrimDb(input: 0, db: 1)).isOk, isTrue);
        expect(
          (await mix.setRecordingInput(
            channel: 0,
            input: 3,
            selected: true,
          )).isOk,
          isTrue,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final split = looper.mixSettingsSnapshot;
        expect(split.loneSideOf(0, 0), 0);

        expect(looper.clear(), EngineResult.ok);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        final live = looper.mixSettingsSnapshot;
        expect(live.loneSideOf(0, 0), isNull);
        expect(live.laneCounts[0], 3);
        expect(live.laneInputs[(0, 2)] ?? 2, 1);
        expect(live.laneOutputs[(0, 2)], 2);
        expect(
          (await settings.loadMixSettings('open test rig')).laneCounts[0],
          3,
        );
      });

      test('a session saved without the console pair is heard on both sides, '
          'as the left one is', () async {
        looper
          ..setMonitorInputMode(input: 0, mode: MonitorMode.on)
          ..setMonitorOutput(input: 0, mask: 1);
        expect((await mix.setMonitorVolume(input: 0, volume: .5)).isOk, isTrue);
        await session.saveAs('Mono');
        expect((await mix.setInputPair(input: 0, paired: true)).isOk, isTrue);
        await session.saveAs('Stereo');

        await session.open(await idOf('Mono'));

        expect(session.state.status, SessionStatus.success);
        for (final input in [0, 1]) {
          expect(looper.monitorMode(input), MonitorMode.on);
          final monitor = looper.allMonitors()[input]!;
          expect(monitor.outputMask, 1);
          expect(monitor.volume, closeTo(.5, 1e-6));
        }
      });
    });

    test('the first session plays back exactly after another one was '
        'recorded, preserved and left', () async {
      await session.saveAs('First');
      final first = track(0);
      await session.saveAs('Second');
      take(1, .25);
      final second = track(1);
      expect(second, isNotEmpty);

      await session.open(await idOf('First'));
      expect(session.state.status, SessionStatus.success);
      expect(session.state.currentSessionName, 'First');
      expect(looper.play(), EngineResult.ok);
      engine.pump();
      expect(track(0), first);
      expect(track(1), isEmpty);

      // The second session was saved with its new take before it was left.
      final saved = await sessions.read(
        await sessions.bundlePathOf(await idOf('Second')),
      );
      expect(saved.session.tracks.map((t) => t.channel), [0, 1]);
      expect((await stemsOf(saved.laneStems))[(1, 0)]!.last, second);
    });

    test(
      'a session that was only played and stopped is not saved again',
      () async {
        await session.saveAs('Other');
        await session.saveAs('Played');
        // Saved while playing; left stopped.
        expect(looper.stopTrack(), EngineResult.ok);
        engine.pump();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(looper.state.tracks.first.state, TrackState.stopped);
        var writes = 0;
        SessionRepository.debugOnSaveWrite = (_) => writes++;

        await session.open(await idOf('Other'));

        expect(session.state.status, SessionStatus.success);
        expect(writes, 0);
      },
    );

    test('a session whose loops do not fit in memory is refused while the '
        'ones before play on (SEG-300)', () async {
      await session.saveAs('Large');
      final large = await idOf('Large');
      await session.newLoop();
      take(0, .25);
      await session.saveAs('Here');
      final here = session.state.currentSessionId;
      final frames = engine.importBytes(256);
      engine.room = frames - 1;

      await session.open(large);

      expect(session.state.status, SessionStatus.failure);
      expect(session.state.error, SessionError.notEnoughMemory);
      expect(session.state.currentSessionId, here);
      expect(looper.state.tracks.first.state, TrackState.playing);
      expect(track(0), everyElement(closeTo(.25, 1e-6)));

      engine.room = frames;
      await session.open(large);
      expect(session.state.currentSessionId, large);
      expect(track(0), everyElement(closeTo(.5, 1e-6)));
    });

    test('opening the open session again brings back what was recorded while '
        'it was read (SEG-288)', () async {
      await session.saveAs('Again');
      final id = await idOf('Again');
      sessions.whileReading = () async => take(1, .25);

      await session.openSong(id, setlist: 'Gig', savedLoops: true);

      expect(session.state.status, SessionStatus.success);
      expect(session.state.currentSessionId, id);
      expect(track(0), everyElement(closeTo(.5, 1e-6)));
      expect(track(1), hasLength(256));
    });

    test('looking for unsaved changes finds a new take and an undone one, '
        'not playback, and touches no file (SEG-176)', () async {
      await session.saveAs('Set');
      Map<String, List<int>> files() => {
        for (final file in directory.listSync(recursive: true))
          if (file is File) file.path: file.readAsBytesSync(),
      };
      final saved = files();
      expect(looper.stopTrack(), EngineResult.ok);
      engine.pump();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      session.checkUnsavedChanges();
      expect(session.state.unsavedChanges, isFalse);

      take(1, .25);
      session.checkUnsavedChanges();
      expect(session.state.unsavedChanges, isTrue);
      expect(files(), saved);

      await session.save();
      session.checkUnsavedChanges();
      expect(session.state.unsavedChanges, isFalse);
    });

    test('a mix edit counts as unsaved from the moment it is made '
        '(SEG-176)', () async {
      await session.saveAs('Set');
      session.checkUnsavedChanges();
      expect(session.state.unsavedChanges, isFalse);

      final edit = mix.setTrackVolume(.5);
      session.checkUnsavedChanges();
      expect(session.state.unsavedChanges, isTrue);
      engine.pump();
      await edit;
      session.checkUnsavedChanges();
      expect(session.state.unsavedChanges, isTrue);

      await session.save();
      session.checkUnsavedChanges();
      expect(session.state.unsavedChanges, isFalse);
    });

    /// Whether the stage marks the session as edited, once the engine and the
    /// settings have settled.
    Future<bool> edited() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
      session.followEdits();
      return session.state.edited;
    }

    /// Which of [actions] mark a session that was just saved. A save after
    /// each one takes the mark away again.
    Future<Map<String, bool>> marking(
      Map<String, Future<void> Function()> actions,
    ) async {
      final marks = <String, bool>{};
      for (final MapEntry(key: name, value: act) in actions.entries) {
        expect(await edited(), isFalse, reason: 'before $name');
        await act();
        marks[name] = await edited();
        await session.save();
        expect(session.state.status, SessionStatus.success, reason: name);
        expect(session.state.edited, isFalse, reason: 'saved after $name');
      }
      return marks;
    }

    test('every edit a save keeps marks the session, and a save takes the '
        'mark away (SEG-193)', () async {
      await session.saveAs('Set');
      final marks = await marking({
        'take': () async => take(1, .25),
        'overdub': () async => take(0, .1),
        'undo': () async => looper.undo(),
        'redo': () async => looper.redo(),
        'mute': () async => looper.setMute(muted: true),
        'unmute': () async => looper.setMute(muted: false),
        'volume': () => mix.setTrackVolume(.5),
        'pan': () => mix.setTrackPan(.3),
        'reverse': () => looper.toggleReverse(channel: 0),
        'speed': () => looper.setSpeed(
          SpeedFactor.values.firstWhere((s) => s != SpeedFactor.normal),
        ),
        'effect': () async => looper.setTrackEffects(
          channel: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        ),
        'effect value': () async => looper.setTrackEffectParam(
          channel: 0,
          index: 0,
          param: 0,
          value: .77,
        ),
        'record timing': () => timing.setTiming(RecordTiming.bar),
        "an empty track's input": () =>
            mix.setRecordingInput(channel: 3, input: 3, selected: true),
        'clear': () async => looper.clearAll([0, 1]),
        'Rec Dub': () => record.setRecDub(value: true),
        'tempo': () => tempo.setTempo(97.3),
        'time signature': () => tempo.setTimeSignature(3, 4),
      });
      expect(marks, {for (final name in marks.keys) name: true});
    });

    test('playing, stopping, input trims and pairs do not mark the session '
        '(SEG-193)', () async {
      // An empty track with one side of the pair, which then records both.
      final routed = await mix.setRecordingInput(
        channel: 3,
        input: 2,
        selected: true,
      );
      expect(routed.isOk, isTrue);
      await session.saveAs('Set');
      final marks = await marking({
        'stop': () async => looper.stopTrack(),
        'play': () async => looper.play(),
        // Stop in Record mutes the track as well (SEG-125).
        'stop in Record': () async {
          looper
            ..setMute(muted: true, byStop: true)
            ..stopTrack();
        },
        'play again': () async {
          looper
            ..setMute(muted: false)
            ..play();
        },
        'trim': () => mix.setInputTrimDb(input: 0, db: 3),
        'pair': () async {
          final linked = await mix.setInputPair(input: 2, paired: true);
          expect(linked.isOk, isTrue);
          expect(looper.mixSettingsSnapshot.laneCounts[3], 3);
        },
        'unpair': () => mix.setInputPair(input: 2, paired: false),
      });
      expect(marks, {for (final name in marks.keys) name: false});
    });

    test('an edit taken back takes the mark away', () async {
      await mix.setTrackVolume(.5);
      await session.saveAs('Set');
      await mix.setTrackVolume(.7);
      expect(await edited(), isTrue);
      await mix.setTrackVolume(.5);
      expect(await edited(), isFalse);
    });

    test('an opened session is not marked, nor when its audio stops', () async {
      expect(looper.setTempo(97.3), isNotNull);
      await session.saveAs('First');
      await session.saveAs('Second');
      take(1, .25);
      await session.open(await idOf('First'));
      expect(session.state.status, SessionStatus.success);
      for (var look = 0; look < 5; look++) {
        expect(await edited(), isFalse, reason: 'look $look');
      }
      looper.stopEngine();
      expect(await edited(), isFalse);
    });

    test('a Save As that fails after its manifest landed leaves no bundle, '
        'and a Retry under the same name saves (SEG-106)', () async {
      SessionRepository.debugOnSaveWrite = (path) {
        if (path.endsWith('/${SessionRepository.mixdownName}')) {
          throw const FileSystemException('Out of Memory');
        }
      };

      await session.saveAs('Mine');

      expect(session.state.status, SessionStatus.failure);
      expect(session.state.error, SessionError.saveFailed);
      expect(session.state.currentSessionName, isNull);
      expect(await sessions.listSessions(), isEmpty);
      expect(directory.listSync(), isEmpty);

      SessionRepository.debugOnSaveWrite = null;
      await session.saveAs('Mine');

      expect(session.state.status, SessionStatus.success);
      expect(session.state.currentSessionName, 'Mine');
      final saved = await sessions.read(
        await sessions.bundlePathOf(await idOf('Mine')),
      );
      expect((await stemsOf(saved.laneStems))[(0, 0)]!.single, isNotEmpty);
    });

    test('a take still recording is finished and saved, not lost', () async {
      await session.saveAs('Target');
      await session.saveAs('Recording');
      expect(looper.record(channel: 1), EngineResult.ok);
      // Half the 256-frame master: in Multi a later take ends by itself
      // after one loop.
      engine
        ..pump(frames: 128, input: .25)
        ..pump(frames: 0);
      expect(engine.snapshot().tracks[1].state, le.TrackState.recording);

      await session.open(await idOf('Target'));

      expect(session.state.status, SessionStatus.success);
      final saved = await sessions.read(
        await sessions.bundlePathOf(await idOf('Recording')),
      );
      expect(saved.session.tracks.map((t) => t.channel), [0, 1]);
      expect((await stemsOf(saved.laneStems))[(1, 0)]!.last, isNotEmpty);
    });

    test('a track armed for the loop top is withdrawn before the outgoing '
        'rig is saved: no take starts, and the bundle holds only what was '
        'there (#1178 Part 4 lows review, 2)', () async {
      await session.saveAs('Target');
      await session.saveAs('Armed');
      // Commands still apply, but time stands still: the loop top the arm
      // waits for never comes unless the Open fails to withdraw it.
      pump.cancel();
      pump = Timer.periodic(
        const Duration(milliseconds: 1),
        (_) => engine.pump(frames: 0),
      );
      expect(
        looper.setTrackRecordTiming(channel: 1, timing: RecordTiming.loopStart),
        EngineResult.ok,
      );
      engine.pump(frames: 64);
      // Let the timing edit settle before the press, as a player's would.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(looper.record(channel: 1), EngineResult.ok);
      engine.pump(frames: 0);
      expect(engine.snapshot().tracks[1].pending, isTrue);

      await session.open(await idOf('Target'));

      expect(session.state.status, SessionStatus.success);
      final armed = engine.snapshot().tracks[1];
      expect(armed.pending, isFalse);
      expect(armed.state, isNot(le.TrackState.recording));
      final saved = await sessions.read(
        await sessions.bundlePathOf(await idOf('Armed')),
      );
      expect(saved.session.tracks.map((t) => t.channel), [0]);
    });

    test(
      'an overdub in progress is punched out and saved, not refused',
      () async {
        await session.saveAs('Target');
        await session.saveAs('Overdub');
        // Let the repository observe the published take before punching in.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(looper.record(), EngineResult.ok);
        engine
          ..pump(frames: 128, input: .25)
          ..pump();
        expect(engine.snapshot().tracks[0].state, le.TrackState.overdubbing);

        await session.open(await idOf('Target'));

        expect(session.state.status, SessionStatus.success);
        final saved = await sessions.read(
          await sessions.bundlePathOf(await idOf('Overdub')),
        );
        // The overdub is kept: layers over the first take.
        expect(
          (await stemsOf(saved.laneStems))[(0, 0)]!.length,
          greaterThan(1),
        );
      },
    );

    test('New session from a session that was only played and stopped saves '
        'nothing of it and empties every track', () async {
      await session.saveAs('Played');
      final played = await sessions.bundlePathOf(await idOf('Played'));
      expect(looper.stopTrack(), EngineResult.ok);
      engine.pump();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final writes = <String>[];
      SessionRepository.debugOnSaveWrite = writes.add;

      await session.newLoop();

      expect(session.state.status, SessionStatus.success);
      expect(session.state.currentSessionName, 'New session 1');
      expect(
        writes.where(
          (path) =>
              path == played ||
              path.startsWith('$played/') ||
              path.startsWith('$played.'),
        ),
        isEmpty,
      );
      for (final track in engine.snapshot().tracks) {
        expect(track.state, le.TrackState.empty);
      }
    });

    test('New session while a take records keeps the take', () async {
      await session.saveAs('Recording');
      expect(looper.record(channel: 1), EngineResult.ok);
      engine
        ..pump(frames: 256, input: .25)
        ..pump();

      await session.newLoop();

      expect(session.state.status, SessionStatus.success);
      final saved = await sessions.read(
        await sessions.bundlePathOf(await idOf('Recording')),
      );
      expect(saved.session.tracks.map((t) => t.channel), [0, 1]);
      expect(engine.snapshot().tracks[1].state, le.TrackState.empty);
    });

    group('a session with recordings lost for good (SEG-58)', () {
      Map<String, List<int>> filesOf(String dir) => {
        for (final file in Directory(dir).listSync(recursive: true))
          if (file is File) file.path: file.readAsBytesSync(),
      };

      /// Saves a session with a take, a track of two lanes and a third track,
      /// then loses the first of the two lanes and the third track. Gives the
      /// original's directory and the recordings its Open names.
      Future<(String, List<AudioToRepair>)> lose() async {
        expect(looper.setLaneCount(channel: 1, count: 2), EngineResult.ok);
        expect(await looper.settleMixSettings(), EngineResult.ok);
        expect(
          looper.setLaneInput(channel: 1, lane: 1, inputChannel: 1),
          EngineResult.ok,
        );
        expect(await looper.settleMixSettings(), EngineResult.ok);
        take(1, .25);
        take(2, .3);
        await session.saveAs('Evening');
        final id = await idOf('Evening');
        final path = await sessions.bundlePathOf(id);
        final saved = (await sessions.read(path)).session;
        expect(saved.tracks[1].lanes, hasLength(2));
        File('$path/${saved.tracks.last.lanes.first.layers.last.file}')
            .deleteSync();
        // Both lanes heard the same input, so they share a file: the first
        // one gets a recording of its own, which is nowhere.
        final manifest = File('$path/${Session.manifestName}');
        final json =
            jsonDecode(manifest.readAsStringSync()) as Map<String, dynamic>;
        final track = (json['tracks'] as List)[1] as Map<String, dynamic>;
        final lane = (track['lanes'] as List).first as Map<String, dynamic>;
        ((lane['layers'] as List).single as Map<String, dynamic>)
          ..['file'] = 'audio/${'0' * 64}.wav'
          ..['audioId'] = 'sha256:${'0' * 64}'
          ..remove('heard')
          ..remove('heardAudio');
        manifest.writeAsStringSync(jsonEncode(json));
        await session.newLoop();
        await session.open(id);
        expect(session.state.error, SessionError.audioDamaged);
        return (path, session.state.audioToRepair);
      }

      test('opens as a new session the engine plays, and every later save '
          'goes there', () async {
        final (original, lost) = await lose();
        final before = filesOf(original);

        final copy = await sessions.copyWithoutAudio(
          original.split('/').last,
          recordings: lost,
        );
        final id = copy.id;
        await session.openCopy(copy);

        expect(session.state.errorMessage, isNull);
        expect(session.state.status, SessionStatus.success);
        expect(session.state.currentSessionId, id);
        expect(session.state.currentSessionName, 'Evening (2)');
        expect(engine.exportTrackLane(1, 0), everyElement(0));
        expect(engine.exportTrackLane(1, 1), isNot(everyElement(0)));
        expect(engine.snapshot().tracks[2].state, le.TrackState.empty);
        expect(filesOf(original), before);

        // By hand, and by itself before another session opens.
        take(3, .4);
        await session.save();
        expect(session.state.status, SessionStatus.success);
        take(4, .2);
        await session.newLoop();
        final kept = await sessions.read(await sessions.bundlePathOf(id));
        expect(kept.session.tracks.map((t) => t.channel), [0, 1, 3, 4]);
        expect(filesOf(original), before);
      });

      test('that then does not open leaves the original and nothing '
          'else', () async {
        final (original, lost) = await lose();
        final before = filesOf(original);
        final names = {for (final s in await sessions.listSessions()) s.id};
        final copy = await sessions.copyWithoutAudio(
          original.split('/').last,
          recordings: lost,
        );
        final id = copy.id;
        final other = guards.enter(
          GuardKind.deviceChange,
          const GuardScope.internal(),
          purpose: 'audio apply',
        );
        await session.openCopy(copy);
        other.release();

        expect(session.state.currentSessionId, isNot(id));
        expect({for (final s in await sessions.listSessions()) s.id}, names);
        expect(filesOf(original), before);
      });
    });

    group('never takes audio away from the open session (SEG-138)', () {
      /// Every file of [id]'s bundle, by path.
      Future<Map<String, List<int>>> filesOf(SessionId id) async {
        final path = await sessions.bundlePathOf(id);
        return {
          for (final entity in Directory(path).listSync(recursive: true))
            if (entity is File) entity.path: entity.readAsBytesSync(),
        };
      }

      /// Waits until the engine has published [done].
      Future<void> until(bool Function() done) async {
        final waited = Stopwatch()..start();
        while (!done()) {
          if (waited.elapsed > const Duration(seconds: 2)) fail('timed out');
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
      }

      Future<void> clearAll() async {
        expect(looper.clearAll([0, 1]), EngineResult.ok);
        await until(() => !looper.state.tracks.any((t) => t.hasContent));
      }

      /// `Other` with one take, then `Kept`, current, with two.
      Future<SessionId> twoTakesSaved() async {
        await session.saveAs('Other');
        take(1, .25);
        await session.saveAs('Kept');
        return session.state.currentSessionId!;
      }

      /// Lets the repository observe what the engine published, as a player's
      /// next press comes well after it.
      Future<void> settled() =>
          Future<void>.delayed(const Duration(milliseconds: 50));

      /// Overdubs one pass of [level] on [channel] and waits for its layer.
      Future<void> overdub(int channel, double level) async {
        await settled();
        final depth = engine.snapshot().tracks[channel].undoDepth;
        expect(looper.record(channel: channel), EngineResult.ok);
        engine.pump(frames: 256, input: level);
        expect(looper.record(channel: channel), EngineResult.ok);
        await until(() {
          final now = engine.snapshot().tracks[channel];
          return !now.layerInFlight && now.undoDepth > depth;
        });
        await until(() => looper.state.tracks[channel].undoDepth > depth);
      }

      Future<void> undo(int channel) async {
        await settled();
        final depth = engine.snapshot().tracks[channel].undoDepth;
        expect(looper.undo(channel: channel), EngineResult.ok);
        await until(
          () => engine.snapshot().tracks[channel].undoDepth == depth - 1,
        );
      }

      /// The layers of [id]'s saved [channel], oldest first.
      Future<List<Float32List>> layersOf(SessionId id, int channel) async =>
          (await stemsOf(
            (await sessions.read(await sessions.bundlePathOf(id))).laneStems,
          ))[(channel, 0)]!;

      final automatic = <String, Future<void> Function()>{
        'opening another session': () async =>
            await session.open(await idOf('Other')),
        'New session': () async => await session.newLoop(),
        'a power-off': () async => await session.saveKeepingAudio(),
      };
      for (final MapEntry(key: name, value: leave) in automatic.entries) {
        test('$name after a Clear all leaves its bundle as it was, and it '
            'opens again with its takes', () async {
          final id = await twoTakesSaved();
          final files = await filesOf(id);
          final takes = [track(0), track(1)];
          await clearAll();

          await leave();

          expect(session.state.status, SessionStatus.success);
          expect(await filesOf(id), files);
          expect(session.state.savedApart, (
            session: 'Kept',
            changes: 'New session 1',
          ));
          final apart = await sessions.read(
            await sessions.bundlePathOf(await idOf('New session 1')),
          );
          expect(apart.session.tracks, isEmpty);

          await session.open(id);
          expect(session.state.status, SessionStatus.success);
          expect([track(0), track(1)], takes);
        });

        test('$name with one take cleared keeps both, and what is left goes '
            'to its own session', () async {
          final id = await twoTakesSaved();
          final files = await filesOf(id);
          final left = track(1);
          expect(looper.clear(), EngineResult.ok);
          await until(() => !looper.state.tracks[0].hasContent);

          await leave();

          expect(session.state.status, SessionStatus.success);
          expect(await filesOf(id), files);
          await session.open(await idOf('New session 1'));
          expect(session.state.status, SessionStatus.success);
          expect(track(0), isEmpty);
          expect(track(1), left);
        });

        test('$name after a take was recorded over, with as many layers, '
            'keeps the saved one, and the new one goes to its own '
            'session', () async {
          final id = await twoTakesSaved();
          final files = await filesOf(id);
          final kept = track(1);
          expect(looper.clear(channel: 1), EngineResult.ok);
          await until(() => !looper.state.tracks[1].hasContent);
          await settled();
          take(1, .75);
          await until(() => looper.state.tracks[1].hasContent);
          final over = track(1);
          expect(over, isNot(kept));
          expect(over, hasLength(kept.length));

          await leave();

          expect(session.state.status, SessionStatus.success);
          expect(await filesOf(id), files);
          expect(session.state.savedApart, (
            session: 'Kept',
            changes: 'New session 1',
          ));
          final made = await idOf('New session 1');
          expect((await layersOf(made, 1)).single, over);
          await session.open(id);
          expect(session.state.status, SessionStatus.success);
          expect(track(1), kept);
        });

        test('$name after a saved overdub was undone and another recorded '
            'keeps the saved one', () async {
          await session.saveAs('Other');
          await overdub(0, .25);
          await session.saveAs('Kept');
          final id = session.state.currentSessionId!;
          final files = await filesOf(id);
          final kept = track(0);
          await undo(0);
          await overdub(0, .125);
          expect(track(0), isNot(kept));

          await leave();

          expect(session.state.status, SessionStatus.success);
          expect(await filesOf(id), files);
          expect(session.state.savedApart?.changes, 'New session 1');
          await session.open(id);
          expect(session.state.status, SessionStatus.success);
          expect(track(0), kept);
        });

        test('$name after an overdub on top saves the open session in '
            'place', () async {
          final id = await twoTakesSaved();
          final before = [track(0), track(1)];
          await overdub(0, .25);
          final after = track(0);

          await leave();

          expect(session.state.status, SessionStatus.success);
          expect(session.state.savedApart, isNull);
          expect(await layersOf(id, 0), [before[0], after]);
          expect(await layersOf(id, 1), [before[1]]);
        });

        test('$name after a saved overdub was only undone saves in place, '
            'with the overdub one Redo away', () async {
          await session.saveAs('Other');
          final base = track(0);
          await overdub(0, .25);
          await session.saveAs('Kept');
          final id = session.state.currentSessionId!;
          final dubbed = track(0);
          await undo(0);

          await leave();

          expect(session.state.status, SessionStatus.success);
          expect(session.state.savedApart, isNull);
          expect(await layersOf(id, 0), [base, dubbed]);
        });

        test('$name after a Clear all taken back saves in place', () async {
          final id = await twoTakesSaved();
          await clearAll();
          await settled();
          expect(looper.undoClearAll().isOk, isTrue);
          await until(
            () => looper.state.tracks.take(2).every((t) => t.hasContent),
          );
          await settled();
          take(2, .75);

          await leave();

          expect(session.state.status, SessionStatus.success);
          expect(session.state.savedApart, isNull);
          final saved = await sessions.read(await sessions.bundlePathOf(id));
          expect(saved.session.tracks.map((t) => t.channel), [0, 1, 2]);
        });

        test('$name from a session opened with its layers: an overdub on '
            'top saves in place, a take recorded over does not', () async {
          await overdub(0, .25);
          await overdub(0, .125);
          await session.saveAs('Kept');
          final id = session.state.currentSessionId!;
          final layers = await layersOf(id, 0);
          expect(layers, hasLength(3));
          await session.saveAs('Other');
          await session.open(id);
          expect(session.state.status, SessionStatus.success);
          expect(looper.play(), EngineResult.ok);
          engine.pump();
          await until(() => looper.state.tracks[0].state == TrackState.playing);
          await overdub(0, .0625);

          await leave();

          expect(session.state.status, SessionStatus.success);
          expect(session.state.savedApart, isNull);
          final grown = await layersOf(id, 0);
          expect(grown, hasLength(4));
          expect(grown.take(3), layers);

          // The rig a power-off leaves is still the open session.
          if (session.state.currentSessionId != id) await session.open(id);
          final files = await filesOf(id);
          expect(looper.clear(), EngineResult.ok);
          await until(() => !looper.state.tracks[0].hasContent);
          await settled();
          take(0, .5);
          await until(() => looper.state.tracks[0].hasContent);
          for (final level in [.25, .125, .0625]) {
            await overdub(0, level);
          }

          if (name == 'opening another session') {
            await session.open(await idOf('Other'));
          } else {
            await leave();
          }

          expect(session.state.savedApart?.session, 'Kept');
          expect(await filesOf(id), files);
        });

        test('$name whose save fails changes nothing', () async {
          final id = await twoTakesSaved();
          final files = await filesOf(id);
          await clearAll();
          SessionRepository.debugOnSaveWrite = (_) =>
              throw const FileSystemException('disk full');

          await leave();

          expect(session.state.status, SessionStatus.failure);
          expect(session.state.error, SessionError.saveFailed);
          expect(session.state.savedApart, isNull);
          expect(session.state.currentSessionId, id);
          expect(await filesOf(id), files);
          expect(
            (await sessions.listSessions()).map((s) => s.name),
            unorderedEquals(['Kept', 'Other']),
          );
        });

        test('$name leaves a session whose manifest cannot be read as it '
            'was', () async {
          final id = await twoTakesSaved();
          File('${await sessions.bundlePathOf(id)}/${Session.manifestName}')
              .writeAsStringSync('{');
          final files = await filesOf(id);
          take(2, .75);

          await leave();

          expect(session.state.status, SessionStatus.success);
          expect(await filesOf(id), files);
          final apart = await sessions.read(
            await sessions.bundlePathOf(await idOf('New session 1')),
          );
          expect(apart.session.tracks.map((t) => t.channel), [0, 1, 2]);
        });
      }

      test('a power-off asked again writes the session it made, not a third '
          'one', () async {
        final id = await twoTakesSaved();
        final files = await filesOf(id);
        await clearAll();
        await session.saveKeepingAudio();
        final made = session.state.currentSessionId;

        await session.saveKeepingAudio();

        expect(session.state.outcome, SessionOutcome.saved);
        expect(session.state.savedApart, isNull);
        expect(session.state.currentSessionId, made);
        expect(await filesOf(id), files);
        expect(await sessions.listSessions(), hasLength(3));
      });

      test('a power-off with a take added writes the open session', () async {
        final id = await twoTakesSaved();
        take(2, .75);

        await session.saveKeepingAudio();

        expect(session.state.outcome, SessionOutcome.saved);
        expect(session.state.currentSessionId, id);
        final saved = await sessions.read(await sessions.bundlePathOf(id));
        expect(saved.session.tracks.map((t) => t.channel), [0, 1, 2]);
        expect(await sessions.listSessions(), hasLength(2));
      });

      test('a session opened and left unchanged is written in place by a '
          'power-off, and not at all by an Open', () async {
        final other = await twoTakesSaved().then((_) => idOf('Other'));
        final id = session.state.currentSessionId!;
        await session.open(other);
        await session.open(id);
        final layers = [await layersOf(id, 0), await layersOf(id, 1)];

        await session.saveKeepingAudio();

        expect(session.state.outcome, SessionOutcome.saved);
        expect(session.state.savedApart, isNull);
        expect(session.state.currentSessionId, id);
        expect([await layersOf(id, 0), await layersOf(id, 1)], layers);

        final files = await filesOf(id);
        await session.open(other);
        expect(session.state.status, SessionStatus.success);
        expect(await filesOf(id), files);
        expect(await sessions.listSessions(), hasLength(2));
      });

      test('a session saved by an older version is known once it is opened: '
          'unchanged it is written in place, a take recorded over is '
          'kept', () async {
        final id = await twoTakesSaved();
        final manifest = File(
          '${await sessions.bundlePathOf(id)}/${Session.manifestName}',
        );
        final older =
            jsonDecode(manifest.readAsStringSync()) as Map<String, dynamic>
              ..['version'] = Session.formatVersion - 1;
        manifest.writeAsStringSync(jsonEncode(older));
        await session.open(await idOf('Other'));
        await session.open(id);
        expect(session.state.status, SessionStatus.success);
        expect(
          session.state.conversion?.fromVersion,
          Session.formatVersion - 1,
        );

        await session.saveKeepingAudio();
        expect(session.state.savedApart, isNull);
        expect(session.state.currentSessionId, id);

        final kept = await layersOf(id, 1);
        expect(looper.clear(channel: 1), EngineResult.ok);
        await until(() => !looper.state.tracks[1].hasContent);
        await settled();
        take(1, .75);
        await session.saveKeepingAudio();
        expect(session.state.savedApart?.session, 'Kept');
        expect(await layersOf(id, 1), kept);
      });

      test(
        'a session opened without its lost recordings: the one it takes '
        'over from keeps its audio, and so does the new one (SEG-58)',
        () async {
          final id = await twoTakesSaved();
          await session.saveAs('Broken');
          final broken = session.state.currentSessionId!;
          await session.open(id);
          final path = await sessions.bundlePathOf(broken);
          final lane = (await sessions.read(path))
              .session
              .tracks[1]
              .lanes
              .single;
          File('$path/${lane.layers.single.file}').deleteSync();
          final (kept, original) = (await filesOf(id), await filesOf(broken));
          await clearAll();
          await session.open(broken);
          expect(session.state.error, SessionError.audioDamaged);
          expect(session.state.savedApart, isNull);

          final copy = await sessions.copyWithoutAudio(
            broken,
            recordings: session.state.audioToRepair,
          );
          await session.openCopy(copy);

          expect(session.state.status, SessionStatus.success);
          expect(session.state.currentSessionId, copy.id);
          expect(session.state.savedApart?.session, 'Kept');
          expect(await filesOf(id), kept);

          final made = await filesOf(copy.id);
          final played = track(0);
          expect(played, isNotEmpty);
          expect(looper.clear(), EngineResult.ok);
          await until(() => !looper.state.tracks[0].hasContent);
          await settled();
          take(0, .75);
          await until(() => looper.state.tracks[0].hasContent);
          await session.saveKeepingAudio();

          expect(session.state.savedApart?.session, 'Broken (2)');
          expect(await filesOf(copy.id), made);
          expect(await filesOf(broken), original);
        },
      );

      test('a session moved to a folder is still known', () async {
        final id = await twoTakesSaved();
        await session.createFolder('Set');
        await session.moveSession(id, folder: 'Set');
        take(2, .75);

        await session.saveKeepingAudio();

        expect(session.state.savedApart, isNull);
        expect(session.state.currentSessionId, id);
      });

      test('Back up to USB of a cleared rig: the drive gets the session as '
          'it was kept, and the rig a session of its own', () async {
        final id = await twoTakesSaved();
        final path = await sessions.bundlePathOf(id);
        final files = await filesOf(id);
        await clearAll();
        Directory('${directory.path}/usb').createSync();
        final drive = FakeDrive(
          '${directory.path}/usb',
          storageIo: FakeStorageIo(),
        );
        addTearDown(drive.close);
        final pedal = _MockPedalRepository();
        when(() => pedal.events).thenAnswer((_) => const Stream.empty());
        final library = LibraryCubit(
          log: silentLog,
          sessions: sessions,
          storage: drive,
          pedal: pedal,
          guards: guards,
          onRestoreEndedAway: ({required restored}) {},
        );
        addTearDown(library.close);

        // The Library's own two steps (backUpLibrarySession).
        await session.saveKeepingAudio();
        await library.backUp(id: id, name: 'Kept', purpose: 'Backing up');

        expect(library.state.backup, isA<LibraryBackupDone>());
        expect(session.state.savedApart, (
          session: 'Kept',
          changes: 'New session 1',
        ));
        expect(await filesOf(id), files);
        final copy = Directory('${drive.mount}/Segno/Sessions/$id');
        expect(
          {
            for (final entity in copy.listSync(recursive: true))
              if (entity is File)
                entity.path.substring(copy.path.length): entity
                    .readAsBytesSync(),
          },
          {
            for (final MapEntry(:key, :value) in files.entries)
              key.substring(path.length): value,
          },
        );
      });

      test('a power-off with no open session saves under the next automatic '
          'name', () async {
        await session.saveKeepingAudio();

        expect(session.state.outcome, SessionOutcome.savedAs);
        expect(session.state.currentSessionName, 'New session 1');
        expect(session.state.savedApart, isNull);
      });
    });
  });
}
