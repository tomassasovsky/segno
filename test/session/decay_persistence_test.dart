import 'dart:async';
import 'dart:io';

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
import 'package:segno/looper/model/overdub_decay.dart';
import 'package:segno/session/application/session_settings_coordinator.dart';
import 'package:segno/session/session.dart';
import 'package:segno_engine/segno_engine.dart'
    show NativeStorageIo, PumpedNativeEngine;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/test_log.dart';

class _DecayStore extends FakeKeyValueStore {
  Completer<void>? pendingWrite;
  bool writeEntered = false;

  @override
  Future<void> setInt(String key, int value) async {
    if ((key == 'looper.overdub_decay' ||
            key.startsWith('track_overdub_decay.')) &&
        pendingWrite != null) {
      writeEntered = true;
      await pendingWrite!.future;
    }
    await super.setInt(key, value);
  }
}

void main() {
  group('durable Decay session capture', () {
    late PumpedNativeEngine engine;
    late LooperRepository looper;
    late TempoSettings tempo;
    late PlaybackSettings playback;
    late RecordSettings record;
    late RecordTimingSettings timing;
    late FxChainPersistence projection;
    late SessionCubit session;
    late SessionRepository sessions;

    /// The id the catalog gave the session saved as [name].
    Future<SessionId> idOf(String name) async =>
        (await sessions.listSessions()).singleWhere((s) => s.name == name).id;
    late PerformanceRepository performance;
    late MixSettingsCoordinator mix;
    late SettingsRepository settings;
    late _DecayStore store;
    late Directory directory;
    late Timer pump;

    setUp(() async {
      engine = PumpedNativeEngine();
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
        (_) => engine.pump(frames: 0),
      );
      directory = Directory.systemTemp.createTempSync('segno-decay-session-');
      store = _DecayStore();
      settings = SettingsRepository(store: store);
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
        guards: GuardRegistry(),
        engine: engine,
        sessionsRoot: () async => directory.path,
        syncDirectory: (_) {},
      );
      performance = PerformanceRepository(
        bootId: () => '',
        storageIo: NativeStorageIo.new,
        guards: GuardRegistry(),
        engine: engine,
        exportsRoot: () async => directory.path,
      );
      session = SessionCubit(
        controls: SessionControls(),
        log: silentLog,
        guards: GuardRegistry(),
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
      expect(
        (await playback.decayControl.setOverdubDecay(
          const DecayAddress.defaults(),
          20,
        )).isOk,
        isTrue,
      );
      expect(looper.record(), EngineResult.ok);
      engine.pump(frames: 256, input: .5);
      expect(looper.record(), EngineResult.ok);
      engine.pump(frames: 0);
    });

    tearDown(() async {
      if (store.pendingWrite case final pending? when !pending.isCompleted) {
        pending.complete();
      }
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

    test(
      'Save As and Save keep explicit Released zero while live is held',
      () async {
        for (final target in [
          (const DecayAddress.defaults(), 80, 20),
          (const DecayAddress.track(0), 75, 0),
        ]) {
          expect(
            (await playback.decayControl.setControllerDecay(
              target.$1,
              target.$2,
              lifetime: playback.decayControl.decayLifetime,
              revision: playback.decayControl.decayRevision(target.$1),
              releasedPercent: target.$3,
            )).isOk,
            isTrue,
          );
        }
        await session.saveAs('Decay held');
        expect(session.state.status, SessionStatus.success);
        var bundle = await sessions.read(
          await sessions.bundlePathOf(await idOf('Decay held')),
        );
        expect(bundle.session.overdubDecay, 20);
        expect(bundle.session.trackOverdubDecayOverrides, {0: 0});
        expect(playback.state.overdubDecay, 80);
        expect(playback.state.trackOverdubDecayOverrides, {0: 75});
        await session.save();
        bundle = await sessions.read(
          await sessions.bundlePathOf(await idOf('Decay held')),
        );
        expect(bundle.session.overdubDecay, 20);
        expect(bundle.session.trackOverdubDecayOverrides, {0: 0});
        expect(playback.state.overdubDecay, 80);
        expect(playback.state.trackOverdubDecayOverrides, {0: 75});
      },
    );

    test(
      'Save waits for an earlier ordinary fixed-track Decay write',
      () async {
        store.pendingWrite = Completer<void>();
        final edit = playback.decayControl.setTrackOverdubDecay(
          channel: 7,
          percent: 45,
        );
        for (var attempt = 0; attempt < 50 && !store.writeEntered; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        expect(store.writeEntered, isTrue);
        var saved = false;
        final save = session.saveAs('Pending').then((_) => saved = true);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(saved, isFalse);
        expect(await sessions.listSessions(), isEmpty);
        store.pendingWrite!.complete();
        expect((await edit).isOk, isTrue);
        await save;
        expect(session.state.status, SessionStatus.success);
        final bundle = await sessions.read(
          await sessions.bundlePathOf(await idOf('Pending')),
        );
        expect(bundle.session.trackOverdubDecayOverrides, {7: 45});
      },
    );

    test(
      'recall restores Custom zero without changing startup preference',
      () async {
        await playback.decayControl.setTrackOverdubDecay(
          channel: 0,
          percent: 0,
        );
        await session.saveAs('Inherited and custom');
        // Opening the current session does nothing (plan Part 4), so
        // recall goes through another current session.
        await session.saveAs('Elsewhere');
        await playback.decayControl.setOverdubDecay(
          const DecayAddress.defaults(),
          50,
        );
        await playback.decayControl.setTrackOverdubDecay(
          channel: 0,
          percent: null,
        );
        await session.open(await idOf('Inherited and custom'));
        expect(session.state.status, SessionStatus.success);
        expect(playback.state.overdubDecay, 20);
        expect(playback.state.trackOverdubDecayOverrides, {0: 0});
        expect(
          playback.decayControl.durableDecaySnapshot,
          DecaySnapshot(defaultPercent: 20, trackOverrides: const {0: 0}),
        );
        expect(await settings.readDecayCheckpoint(channel: null), 50);
        expect(await settings.readDecayCheckpoint(channel: 0), isNull);
      },
    );
  });
}
