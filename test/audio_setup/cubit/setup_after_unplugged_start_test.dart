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

  /// Starts the console with the interface unplugged.
  setUp(() async {
    engine = FakeAudioEngine()..startResult = le.EngineResult.device;
    poll = StreamController<void>.broadcast();
    recoveryPoll = StreamController<void>.broadcast();
    repository = LooperRepository(engine: engine, ticker: poll.stream);
    settings = SettingsRepository(store: FakeKeyValueStore());
    await settings.saveAudioConfig(saved);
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
      unopenedConfig: boot.recoveryConfig,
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
  });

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
      expectSaved();
      await plugIn();
      expect(setup.state.status, AudioSetupStatus.running);
      expectSaved();
    },
  );

  test('Apply of the buffer keeps every other saved value', () async {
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
      ),
    );
  });

  test('Apply before the interface is back asks for the saved interface, and '
      'loses nothing when it does not open', () async {
    setup
      ..editBuffer(128)
      ..applyDraft();
    await pumpEventQueue();

    expect(engine.lastConfig?.playbackDeviceId, ':2,0');
    expect(engine.lastConfig?.captureDeviceId, ':2,1');
    expect(engine.lastConfig?.sampleRate, 44100);
    expect(engine.lastConfig?.maxLoopFrames, 5 * 60 * 44100);
    expect(setup.state.status, AudioSetupStatus.error);
    expectSaved();
    expect(await settings.loadAudioConfig(), saved);

    await plugIn();
    expect(setup.state.status, AudioSetupStatus.running);
    expectSaved();
  });

  test('unplugged later in that run, the message names it', () async {
    await plugIn();
    expect(setup.state.deviceConnectivity, DeviceConnectivity.none);
    engine.devices = const [];
    await tick(present: false);
    expect(setup.state.deviceConnectivity, DeviceConnectivity.lost);
    expect(setup.state.connectivityDeviceName, 'Scarlett 4i4 USB');
  });
}
