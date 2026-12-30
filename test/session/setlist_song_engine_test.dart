import 'dart:async';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/setlists_sessions.dart';
import 'package:segno/app/settings_mix_persistence.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/playback_settings.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/settings_owners.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/session/application/session_settings_coordinator.dart';
import 'package:segno/session/session.dart';
import 'package:segno/setlists/setlists.dart';
import 'package:segno_engine/segno_engine.dart'
    show NativeStorageIo, PumpedNativeEngine;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/test_log.dart';

/// Reports that it stopped, as an engine with a device does.
class _Engine extends PumpedNativeEngine {
  bool _stopped = false;

  @override
  le.EngineResult start(le.EngineConfig config) {
    _stopped = false;
    return super.start(config);
  }

  @override
  le.EngineResult stop() {
    _stopped = true;
    return super.stop();
  }

  @override
  le.EngineSnapshot snapshot() {
    final now = super.snapshot();
    return _stopped ? now.copyWith(isRunning: false) : now;
  }
}

/// Refuses the writes of the monitors while [refuse] is set.
class _Store extends FakeKeyValueStore {
  bool refuse = false;

  @override
  Future<void> setString(String key, String value) async {
    if (refuse && key.startsWith('monitor_input_mode')) {
      throw StateError('storage refused $key');
    }
    await super.setString(key, value);
  }
}

/// A song of a set (SEG-309) opened, looped over and left, through a real
/// [SessionCubit] on the real engine.
void main() {
  group('A song of a set, on the real engine', () {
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
    late _Store store;
    late Timer pump;
    late SessionId azizam;
    late SessionId sapphire;

    /// Records a 256-frame take of [level] on [channel] and leaves it
    /// playing.
    void take(int channel, double level) {
      expect(looper.record(channel: channel), EngineResult.ok);
      engine.pump(frames: 256, input: level);
      expect(looper.record(channel: channel), EngineResult.ok);
      engine.pump();
    }

    setUp(() async {
      engine = _Engine();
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
      directory = Directory.systemTemp.createTempSync('segno-song-');
      final settings = SettingsRepository(store: store = _Store());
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
        controls: sessions.controls,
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
      // Two saved songs: one with a loop, and one that is all setup.
      take(0, .5);
      await session.saveAs('Azizam');
      azizam = session.state.currentSessionId!;
      await session.newLoop();
      await session.saveAs('Sapphire');
      sapphire = session.state.currentSessionId!;
    });

    tearDown(() async {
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

    bool empty() => looper.state.tracks.every((track) => !track.hasContent);

    /// Waits until [done].
    Future<void> until(bool Function() done) async {
      final waited = Stopwatch()..start();
      while (!done()) {
        if (waited.elapsed > const Duration(seconds: 3)) fail('timed out');
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
    }

    Future<SessionSummary> summaryOf(SessionId id) async =>
        (await sessions.listSessions()).singleWhere((s) => s.id == id);

    /// The sessions beside the two songs, less the automatic ones.
    Future<List<(String, String?)>> apart() async => [
      for (final summary in await sessions.listSessions())
        if (summary.id != azizam &&
            summary.id != sapphire &&
            !summary.name.startsWith('New session'))
          (summary.name, summary.folder),
    ];

    Future<void> open(SessionId id, {bool savedLoops = false}) =>
        session.openSong(id, setlist: 'Friday gig', savedLoops: savedLoops);

    /// As on [day], for what is saved apart.
    Future<void> on(int day, Future<void> Function() body) =>
        withClock(Clock.fixed(DateTime(2026, 12, day)), body);

    test('opens with its tracks empty and its session untouched', () async {
      await open(azizam);

      expect(session.state.status, SessionStatus.success);
      expect(session.state.currentSessionName, 'Azizam');
      expect(empty(), isTrue);
      expect((await summaryOf(azizam)).trackCount, 1);
    });

    test('opens with its saved loops when it is asked to', () async {
      await open(azizam, savedLoops: true);

      expect(looper.state.tracks.first.hasContent, isTrue);
    });

    test('what is looped over it is saved apart in the folder of the set as '
        'the next one opens, once a day under the plain name', () async {
      await on(26, () async {
        await open(sapphire);
        take(1, .25);
        await open(azizam);
        expect(session.state.currentSessionId, azizam);
        expect(empty(), isTrue);
        expect(await apart(), [('Sapphire 26 Dec', 'Friday gig')]);
        expect((await summaryOf(sapphire)).trackCount, 0);

        await open(sapphire);
        take(1, .25);
        await open(azizam);
      });

      expect(
        await apart(),
        unorderedEquals([
          ('Sapphire 26 Dec', 'Friday gig'),
          ('Sapphire 26 Dec 2', 'Friday gig'),
        ]),
      );
      expect(await sessions.listFolders(), ['Friday gig']);
    });

    test('a song that looped nothing, or only played its saved loops, saves '
        'nothing', () async {
      await open(sapphire);
      await open(azizam, savedLoops: true);
      looper.play();
      engine.pump();
      looper.stopTrack();
      engine.pump();
      await open(sapphire);

      expect(await apart(), isEmpty);
      expect((await summaryOf(azizam)).trackCount, 1);
    });

    test('a Save keeps the loops of a song that opened empty, and writes what '
        'is looped over it apart', () async {
      await on(26, () async {
        await open(azizam);
        take(1, .25);
        await session.save();
      });

      expect(session.state.outcome, SessionOutcome.savedAs);
      expect(session.state.savedApart, (
        session: 'Azizam',
        changes: 'Azizam 26 Dec',
      ));
      expect(session.state.currentSessionName, 'Azizam 26 Dec');
      expect((await summaryOf(azizam)).populatedChannels, [0]);
      expect(await apart(), [('Azizam 26 Dec', 'Friday gig')]);
    });

    test('a Save of a song with no loops of its own writes it', () async {
      await open(sapphire);
      take(1, .25);
      await session.save();

      expect(session.state.outcome, SessionOutcome.saved);
      expect((await summaryOf(sapphire)).trackCount, 1);
      expect(await apart(), isEmpty);

      // It has loops of its own now, and they are the ones in the rig.
      take(0, .25);
      await session.save();
      expect(session.state.outcome, SessionOutcome.saved);
      expect(session.state.currentSessionId, sapphire);
      expect((await summaryOf(sapphire)).trackCount, 2);
      expect(await apart(), isEmpty);
    });

    test('a song that opens by a retry keeps its loops from a Save', () async {
      looper.setMonitorInputMode(input: 0, mode: MonitorMode.on);
      store.refuse = true;
      await open(azizam);
      expect(session.state.bootRecoveryRequired, isTrue);
      // The failed open stops the engine; a retry comes after that is seen.
      final seen = looper.looperState.listen((_) {});
      addTearDown(seen.cancel);
      await until(() => !looper.state.status.isConnected);
      store.refuse = false;
      await session.retryLoadedSession();
      expect(session.state.status, SessionStatus.success);

      await on(26, () async {
        expect(looper.startEngine(looper.lastEngineConfig!), EngineResult.ok);
        // The restarted engine is given its settings again first.
        await until(() => looper.record(channel: 1) == EngineResult.ok);
        engine.pump(frames: 256, input: .25);
        expect(looper.record(channel: 1), EngineResult.ok);
        engine.pump();
        await session.save();
      });

      expect((await summaryOf(azizam)).populatedChannels, [0]);
      expect(await apart(), [('Azizam 26 Dec', 'Friday gig')]);
    });

    test('a song that is open already is filed under the setlist it is played '
        'from now', () async {
      await on(26, () async {
        await open(sapphire);
        await session.openSong(
          sapphire,
          setlist: 'Saturday gig',
          savedLoops: false,
        );
        take(1, .25);
        await open(azizam);
      });

      expect(await apart(), [('Sapphire 26 Dec', 'Saturday gig')]);
    });

    test('a power-off saves its loops apart', () async {
      await on(26, () async {
        await open(sapphire);
        take(1, .25);
        await session.saveKeepingAudio();
      });

      expect(session.state.savedApart, (
        session: 'Sapphire',
        changes: 'Sapphire 26 Dec',
      ));
      expect(await apart(), [('Sapphire 26 Dec', 'Friday gig')]);
      expect((await summaryOf(sapphire)).trackCount, 0);
    });

    test('the open session opens again as a song, saved first', () async {
      await session.open(azizam);
      take(1, .25);

      await open(azizam);

      expect(session.state.currentSessionId, azizam);
      expect(empty(), isTrue);
      expect((await summaryOf(azizam)).trackCount, 2);
    });

    test('the open session with an edited route opens again as a song with its '
        'saved loops, and the route is saved', () async {
      await session.open(azizam);
      expect(
        looper.setLaneOutput(channel: 0, lane: 0, mask: 1),
        EngineResult.ok,
      );
      engine.pump();

      await open(azizam, savedLoops: true);
      await open(sapphire);
      await session.open(azizam);

      expect(looper.state.tracks.first.lanes.first.outputMask, 1);
      expect(await apart(), isEmpty);
    });

    test('the open session, cleared and edited, opens again as a song with the '
        'loops it was saved with', () async {
      await session.open(azizam);
      expect(looper.clear(), EngineResult.ok);
      engine.pump();
      await until(empty);

      await open(azizam, savedLoops: true);

      expect(session.state.currentSessionId, azizam);
      expect(looper.state.tracks.first.hasContent, isTrue);
    });

    test('a session opened from the Library after a set is saved to '
        'itself', () async {
      await open(sapphire);
      await session.open(azizam);
      take(1, .25);
      await session.open(sapphire);

      expect((await summaryOf(azizam)).trackCount, 2);
      expect(await apart(), isEmpty);
    });

    test('a set: Next song waits for the loops to stop, then opens the next '
        'one, and the loops of the first are saved apart', () async {
      final setlists = SetlistsCubit(
        sessions: sessions,
        looper: looper,
        log: silentLog,
      );
      addTearDown(setlists.close);
      final following = session.stream.listen(
        (state) => handSessionsToSetlists(setlists, state),
      );
      addTearDown(following.cancel);
      handSessionsToSetlists(setlists, session.state);
      await setlists.load();
      await setlists.create('Friday gig');
      final id = setlists.state.setlists.single.id;
      await setlists.addSongs(id, [sapphire, azizam]);

      // The first song is the open session, opened again as a song.
      setlists.start(id);
      await until(() => setlists.state.now == sapphire);
      expect(empty(), isTrue);

      take(1, .25);
      sessions.controls.setlistCommand(const NextSongCommand());
      expect(setlists.state.waiting, azizam);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(session.state.currentSessionId, sapphire);

      looper.stopTrack(channel: 1);
      await until(() => setlists.state.now == azizam);
      expect(setlists.state.waiting, isNull);
      expect(session.state.currentSessionId, azizam);
      expect((await apart()).single.$2, 'Friday gig');

      // With nothing playing it opens at once, and after the last song there
      // is none.
      sessions.controls.setlistCommand(const PreviousSongCommand());
      await until(() => setlists.state.now == sapphire);
      sessions.controls.setlistCommand(const PreviousSongCommand());
      expect(setlists.state.opening, isNull);

      // Closing waits for the file.
      await setlists.close();
      expect(
        (await sessions.readSetlists()).playing,
        SetlistPosition(setlist: id, song: sapphire),
      );
    });
  });
}
