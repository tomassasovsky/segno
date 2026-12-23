import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/settings_mix_persistence.dart';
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
import 'package:settings_repository/settings_repository.dart';

import '../helpers/test_log.dart';

/// Open's preservation (plan D7, D8) through a real [SessionCubit] on the
/// real engine, with the real fingerprint: nothing stubbed between the
/// press and the bundle on disk (Part 4 review, findings 1 to 3).
void main() {
  group('Open on the real engine', () {
    late PumpedNativeEngine engine;
    late GuardRegistry guards;
    late LooperRepository looper;
    late TempoSettings tempo;
    late PlaybackSettings playback;
    late RecordSettings record;
    late RecordTimingSettings timing;
    late FxChainPersistence projection;
    late SessionCubit session;
    late SessionRepository sessions;
    late PerformanceRepository performance;
    late MixSettingsCoordinator mix;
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
      engine = PumpedNativeEngine();
      guards = GuardRegistry();
      looper = LooperRepository(engine: engine);
      expect(
        looper.startEngine(
          const EngineConfig(
            sampleRate: 48000,
            inputChannels: 2,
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
      final settings = SettingsRepository(store: FakeKeyValueStore());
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
      sessions = SessionRepository(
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
      expect(saved.laneStems[(1, 0)]!.last, second);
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
      expect(saved.laneStems[(0, 0)]!.single, isNotEmpty);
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
      expect(saved.laneStems[(1, 0)]!.last, isNotEmpty);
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
        expect(saved.laneStems[(0, 0)]!.length, greaterThan(1));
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

    group('never takes audio away from the open session (SEG-138)', () {
      /// Every file of [id]'s bundle, by path.
      Future<Map<String, List<int>>> filesOf(SessionId id) async {
        final path = await sessions.bundlePathOf(id);
        return {
          for (final file in Directory(path).listSync().whereType<File>())
            file.path: file.readAsBytesSync(),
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

      final automatic = <String, Future<void> Function()>{
        'opening another session': () async =>
            await session.open(await idOf('Other')),
        'New session': () async => await session.newLoop(),
        'a power-off': () async => await session.saveForPowerOff(),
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
        await session.saveForPowerOff();
        final made = session.state.currentSessionId;

        await session.saveForPowerOff();

        expect(session.state.outcome, SessionOutcome.saved);
        expect(session.state.savedApart, isNull);
        expect(session.state.currentSessionId, made);
        expect(await filesOf(id), files);
        expect(await sessions.listSessions(), hasLength(3));
      });

      test('a power-off with a take added writes the open session', () async {
        final id = await twoTakesSaved();
        take(2, .75);

        await session.saveForPowerOff();

        expect(session.state.outcome, SessionOutcome.saved);
        expect(session.state.currentSessionId, id);
        final saved = await sessions.read(await sessions.bundlePathOf(id));
        expect(saved.session.tracks.map((t) => t.channel), [0, 1, 2]);
        expect(await sessions.listSessions(), hasLength(2));
      });

      test('a power-off with no open session saves under the next automatic '
          'name', () async {
        await session.saveForPowerOff();

        expect(session.state.outcome, SessionOutcome.savedAs);
        expect(session.state.currentSessionName, 'New session 1');
        expect(session.state.savedApart, isNull);
      });
    });
  });
}
