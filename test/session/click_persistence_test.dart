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
import 'package:segno/session/application/session_settings_coordinator.dart';
import 'package:segno/session/session.dart';
import 'package:segno_engine/segno_engine.dart'
    show NativeStorageIo, PumpedNativeEngine;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/test_log.dart';

class _ClickStore extends FakeKeyValueStore {
  Completer<void>? pendingWrite;
  bool writeEntered = false;
  bool delayMode = false;

  @override
  Future<void> setInt(String key, int value) async {
    if (key == 'tempo.click_mode' && delayMode && pendingWrite != null) {
      writeEntered = true;
      await pendingWrite!.future;
    }
    await super.setInt(key, value);
  }

  @override
  Future<void> setDouble(String key, double value) async {
    if (key == 'tempo.click_volume' && pendingWrite != null) {
      writeEntered = true;
      await pendingWrite!.future;
    }
    await super.setDouble(key, value);
  }
}

void main() {
  group('durable Click session capture', () {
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
    late _ClickStore store;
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
      directory = Directory.systemTemp.createTempSync('segno-click-session-');
      store = _ClickStore();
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
      expect((await tempo.clickVolumeOwner.set(.4)).isOk, isTrue);
      expect(looper.record(), EngineResult.ok);
      engine.pump(frames: 256, input: .5);
      expect(looper.record(), EngineResult.ok);
      engine.pump();
      expect(engine.snapshot().tracks.first.state, le.TrackState.playing);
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
      'Save As and Save capture Released without changing held audio',
      () async {
        expect(
          (await tempo.clickVolumeControl.setControllerClickVolume(
            1.6,
            releasedVolume: .4,
            lifetime: tempo.clickVolumeOwner.lifetime,
          )).isOk,
          isTrue,
        );
        await session.saveAs('Click held');
        expect(session.state.status, SessionStatus.success);
        var bundle = await sessions.read(
          await sessions.bundlePathOf(await idOf('Click held')),
        );
        expect(bundle.session.clickVolume, closeTo(.4, 1e-6));
        expect(tempo.clickVolumeOwner.value, closeTo(1.6, 1e-6));
        expect(looper.sessionTransport.clickVolume, closeTo(1.6, 1e-6));
        await session.save();
        bundle = await sessions.read(
          await sessions.bundlePathOf(await idOf('Click held')),
        );
        expect(bundle.session.clickVolume, closeTo(.4, 1e-6));
        expect(tempo.clickVolumeOwner.value, closeTo(1.6, 1e-6));
        expect(await settings.readClickVolumeCheckpoint(), closeTo(.4, 1e-6));
      },
    );

    test('Save waits for an earlier ordinary Click write', () async {
      store.pendingWrite = Completer<void>();
      final edit = tempo.clickVolumeOwner.set(1.2);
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
      expect(bundle.session.clickVolume, closeTo(1.2, 1e-6));
    });

    test('Hear click Save As and Save retain Released, not Held', () async {
      expect((await tempo.clickModeOwner.set(ClickMode.off)).isOk, isTrue);
      expect(
        (await tempo.clickModeControl.setControllerClickMode(
          ClickMode.playRec,
          releasedMode: ClickMode.off,
          lifetime: tempo.clickModeOwner.lifetime,
          revision: tempo.clickModeOwner.revision,
        )).isOk,
        isTrue,
      );
      await session.saveAs('Held mode');
      expect(session.state.status, SessionStatus.success);
      var bundle = await sessions.read(
        await sessions.bundlePathOf(await idOf('Held mode')),
      );
      expect(bundle.session.clickMode, ClickMode.off);
      expect(engine.snapshot().clickMode, le.ClickMode.playRec);
      expect(tempo.clickModeControl.clickModeSnapshot?.mode, ClickMode.playRec);
      expect(bundle.session.clickVolume, closeTo(.4, 1e-6));
      expect((await tempo.clickVolumeOwner.set(.7)).isOk, isTrue);
      await session.save();
      expect(session.state.status, SessionStatus.success);
      bundle = await sessions.read(
        await sessions.bundlePathOf(await idOf('Held mode')),
      );
      expect(bundle.session.clickVolume, closeTo(.7, 1e-6));
      expect(bundle.session.clickMode, ClickMode.off);
      expect(engine.snapshot().clickMode, le.ClickMode.playRec);
      expect(await settings.readClickModeCheckpoint(), 0);
    });

    test(
      'Session capture waits for pending Hear click before saving',
      () async {
        store
          ..delayMode = true
          ..pendingWrite = Completer<void>();
        final edit = tempo.clickModeOwner.set(ClickMode.rec);
        for (var attempt = 0; attempt < 50 && !store.writeEntered; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        expect(store.writeEntered, isTrue);
        var saved = false;
        final save = session.saveAs('Pending mode').then((_) => saved = true);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(saved, isFalse);
        expect(await sessions.listSessions(), isEmpty);
        store.pendingWrite!.complete();
        expect((await edit).isOk, isTrue);
        await save;
        expect(session.state.status, SessionStatus.success);
        final bundle = await sessions.read(
          await sessions.bundlePathOf(await idOf('Pending mode')),
        );
        expect(bundle.session.clickMode, ClickMode.rec);
        expect(engine.snapshot().clickMode, le.ClickMode.rec);
      },
    );

    test(
      'recall restores explicit Off without rewriting startup mode',
      () async {
        expect((await tempo.clickModeOwner.set(ClickMode.off)).isOk, isTrue);
        await session.saveAs('No click');
        // Opening the current session does nothing (plan Part 4), so
        // recall goes through another current session.
        await session.saveAs('Elsewhere');
        expect(
          (await tempo.clickModeOwner.set(ClickMode.playRec)).isOk,
          isTrue,
        );
        await session.open(await idOf('No click'));
        expect(session.state.status, SessionStatus.success);
        expect(tempo.clickModeControl.clickModeSnapshot?.mode, ClickMode.off);
        expect(tempo.clickModeOwner.durable, ClickMode.off);
        expect(engine.snapshot().clickMode, le.ClickMode.off);
        expect(await settings.readClickModeCheckpoint(), 3);
      },
    );

    test(
      'recall restores saved Click without rewriting startup gain',
      () async {
        await session.saveAs('Quiet');
        // Opening the current session does nothing (plan Part 4), so
        // recall goes through another current session.
        await session.saveAs('Elsewhere');
        expect((await tempo.clickVolumeOwner.set(1.4)).isOk, isTrue);
        await session.open(await idOf('Quiet'));
        expect(session.state.status, SessionStatus.success);
        expect(tempo.clickVolumeOwner.value, closeTo(.4, 1e-6));
        expect(tempo.clickVolumeOwner.durable, closeTo(.4, 1e-6));
        expect(await settings.readClickVolumeCheckpoint(), closeTo(1.4, 1e-6));
      },
    );
  });
}
