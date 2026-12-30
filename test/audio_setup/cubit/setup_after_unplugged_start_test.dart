import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart' hide AudioDevice;
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/app/app.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/test_log.dart';

/// Setup after a start with the interface unplugged (SEG-315), through the
/// boot, the recovery and the repository themselves.
void main() {
  // None of these is a default.
  const saved = StoredAudioConfig(
    sampleRate: 44100,
    bufferFrames: 256,
    maxLoopMinutes: 5,
    playbackDeviceId: ':2,0',
    captureDeviceId: ':2,1',
  );
  const devices = [
    le.AudioDevice(
      id: ':2,0',
      name: 'Scarlett 4i4 USB',
      isDefault: false,
      isInput: false,
    ),
    le.AudioDevice(
      id: ':2,1',
      name: 'Scarlett 4i4 USB',
      isDefault: false,
      isInput: true,
    ),
  ];

  late FakeAudioEngine engine;
  late LooperRepository repository;
  late SettingsRepository settings;
  late StreamController<void> poll;
  late StreamController<void> recoveryPoll;
  late AudioSetupCubit setup;

  /// Starts the console on [config], with [listed] plugged in and nothing
  /// that opens.
  Future<void> start(
    StoredAudioConfig config, {
    List<le.AudioDevice> listed = const [],
  }) async {
    engine = FakeAudioEngine()
      ..startResult = le.EngineResult.device
      ..devices = listed;
    poll = StreamController<void>.broadcast();
    recoveryPoll = StreamController<void>.broadcast();
    repository = LooperRepository(engine: engine, ticker: poll.stream);
    settings = SettingsRepository(store: FakeKeyValueStore());
    await settings.saveAudioConfig(config);
    final mix = testMixSettings(repository, settings: settings);
    final boot = await tryAutoStartEngine(
      repository: repository,
      settings: settings,
      mixSettings: mix,
    );
    expect(boot.started, isFalse);
    setup = AudioSetupCubit(
      log: silentLog,
      repository: repository,
      settings: settings,
      savedConfig: await settings.loadAudioConfig(),
      guards: GuardRegistry(),
      backing: testBackingRepository(),
    );
    final recovery = AudioRecoveryCubit(
      looper: repository,
      recoveryConfig: boot.recoveryConfig,
      ticker: recoveryPoll.stream,
    );
    // As the app does (app.dart).
    final waiting = recovery.stream.listen(
      (state) => setup.setWaitingForDevice(
        waiting: state.status == AudioRecoveryStatus.waitingForDevice,
      ),
    );
    addTearDown(() async {
      await waiting.cancel();
      await recovery.close();
      await setup.close();
      await mix.close();
      await repository.dispose();
      await poll.close();
      await recoveryPoll.close();
    });
    await recovery.load();
    await pumpEventQueue();
  }

  Future<void> tick({required bool present}) async {
    engine.nextSnapshot = engine.nextSnapshot.copyWith(
      isRunning: present || engine.nextSnapshot.isRunning,
      devicePresent: present,
      sampleRate: 44100,
      bufferFrames: 256,
    );
    poll.add(null);
    await pumpEventQueue();
  }

  Future<void> plugIn() async {
    engine
      ..startResult = le.EngineResult.ok
      ..devices = devices;
    recoveryPoll.add(null);
    await pumpEventQueue();
    await tick(present: true);
  }

  void expectSaved({int bufferFrames = 256}) {
    final state = setup.state;
    expect(state.playbackDeviceId, ':2,0');
    expect(state.captureDeviceId, ':2,1');
    expect(state.sampleRate, 44100);
    expect(state.bufferFrames, bufferFrames);
    expect(state.maxLoopMinutes, 5);
  }

  test(
    'Setup shows the saved values before and after it is plugged in',
    () async {
      await start(saved);
      expectSaved();
      await plugIn();
      expect(setup.state.status, AudioSetupStatus.running);
      expectSaved();
    },
  );

  test('Apply of the buffer keeps every other saved value', () async {
    await start(saved);
    await plugIn();
    engine.nextSnapshot = engine.nextSnapshot.copyWith(bufferFrames: 128);
    setup
      ..editBuffer(128)
      ..applyDraft();
    await pumpEventQueue();

    expectSaved(bufferFrames: 128);
    expect(engine.lastConfig?.playbackDeviceId, ':2,0');
    expect(engine.lastConfig?.captureDeviceId, ':2,1');
    expect(engine.lastConfig?.sampleRate, 44100);
    expect(engine.lastConfig?.maxLoopFrames, 5 * 60 * 44100);
    expect(
      await settings.loadAudioConfig(),
      const StoredAudioConfig(
        sampleRate: 44100,
        bufferFrames: 128,
        maxLoopMinutes: 5,
        playbackDeviceId: ':2,0',
        captureDeviceId: ':2,1',
        deviceName: 'Scarlett 4i4 USB',
      ),
    );
  });

  test('Apply before the interface is back asks for the saved interface, and '
      'loses nothing when it does not open', () async {
    await start(saved);
    setup
      ..editBuffer(128)
      ..applyDraft();
    await pumpEventQueue();

    expect(engine.lastConfig?.playbackDeviceId, ':2,0');
    expect(engine.lastConfig?.captureDeviceId, ':2,1');
    expect(engine.lastConfig?.sampleRate, 44100);
    expect(engine.lastConfig?.maxLoopFrames, 5 * 60 * 44100);
    expect(setup.state.status, AudioSetupStatus.error);
    expect(setup.state.error, AudioSetupError.openDeviceFailed);
    expectSaved();
    expect(await settings.loadAudioConfig(), saved);

    await plugIn();
    expect(setup.state.status, AudioSetupStatus.running);
    expect(setup.state.error, isNull);
    expect(setup.state.errorDetail, isNull);
    expectSaved();
  });

  test('unplugged later in that run, the message names it', () async {
    await start(saved);
    await plugIn();
    expect(setup.state.deviceConnectivity, DeviceConnectivity.none);
    engine.devices = const [];
    await tick(present: false);
    expect(setup.state.deviceConnectivity, DeviceConnectivity.lost);
    expect(setup.state.connectivityDeviceName, 'Scarlett 4i4 USB');
  });

  test('the saved name shows while it is unplugged, and is saved when it '
      'opens', () async {
    await start(saved);
    // Saved before names were.
    expect(setup.state.connectivityDeviceName, '');
    await plugIn();
    final named = await settings.loadAudioConfig();
    expect(named?.deviceName, 'Scarlett 4i4 USB');
    expect(named?.playbackDeviceId, ':2,0');
    expect(named?.captureDeviceId, ':2,1');

    await start(named!);
    expect(setup.state.connectivityDeviceName, 'Scarlett 4i4 USB');
    expect(setup.state.deviceConnectivity, DeviceConnectivity.waiting);
    expectSaved();
    // An apply that fails still leaves the message with the name.
    setup
      ..editBuffer(128)
      ..applyDraft();
    await pumpEventQueue();
    expect(setup.state.connectivityDeviceName, 'Scarlett 4i4 USB');
    expect(await settings.loadAudioConfig(), named);
  });

  test('the saved settings can be tried again as they are', () async {
    await start(saved);
    setup.editBuffer(256);
    expect(setup.state.draft, isNotNull);
    engine
      ..startResult = le.EngineResult.ok
      ..lastConfig = null;
    setup.applyDraft();
    await tick(present: true);
    expect(engine.lastConfig?.playbackDeviceId, ':2,0');
    expect(setup.state.status, AudioSetupStatus.running);
    expectSaved();
    // Once it runs, the same settings are no draft.
    setup.editBuffer(256);
    expect(setup.state.draft, isNull);
  });

  test(
    "the console's own pick is not shown as saved, until it opens",
    () async {
      const none = StoredAudioConfig(sampleRate: 44100, bufferFrames: 256);
      await start(none, listed: devices);
      expect(setup.state.playbackDeviceId, '');
      expect(setup.state.captureDeviceId, '');
      expect(setup.state.sampleRate, 44100);
      expect(setup.state.bufferFrames, 256);
      // The recovery already tried its pick once; it tries again when plugged
      // in again.
      engine.devices = const [];
      recoveryPoll.add(null);
      await pumpEventQueue();
      setup.editBuffer(128);
      await plugIn();
      expect(engine.lastConfig?.playbackDeviceId, ':2,0');
      expect(setup.state.playbackDeviceId, ':2,0');
      expect(setup.state.captureDeviceId, ':2,1');
      expect(setup.state.draft?.playbackDeviceId, ':2,0');
      expect((await settings.loadAudioConfig())?.playbackDeviceId, '');
    },
  );
}
