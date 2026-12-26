import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:controller_repository/controller_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/app_runtime.dart';
import 'package:segno/app/audio_bootstrap.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/monitor_migration.dart';
import 'package:segno/session/session.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:settings_repository/system.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:update_repository/update_repository.dart';
import 'package:usb_storage_client/usb_storage_client.dart';

import '../helpers/helpers.dart';

class _Sessions extends Mock implements SessionRepository;

/// The app over the console's settings file, on a drive that takes no more
/// writes: the audio goes on, and the last values are in the file once there
/// is room (SEG-303).
void main() {
  late Directory root;
  late File file;
  late FakeAudioEngine engine;
  late LooperRepository repository;
  late SettingsRepository settings;
  late MixSettingsCoordinator mix;

  /// Holds the end of every write while set, as a drive that hangs does.
  Completer<void>? hung;

  /// Completes when a write is held.
  late Completer<void> held;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    root = Directory.systemTemp.createTempSync('segno_full_drive');
    addTearDown(() => root.deleteSync(recursive: true));
    file = File('${root.path}/shared_preferences.json');
    engine = FakeAudioEngine();
    repository = LooperRepository(
      engine: engine,
      ticker: const Stream<void>.empty(),
    );
    addTearDown(repository.dispose);
    hung = null;
    held = Completer();
    settings = SettingsRepository(
      store: JsonFileKeyValueStore(
        directory: () async => root,
        syncDirectory: (_) async {
          if (hung case final hung?) {
            if (!held.isCompleted) held.complete();
            await hung.future;
          }
        },
        log: (_) {},
      ),
    );
    mix = testMixSettings(repository, settings: settings);
  });

  /// A folder in the way of the file each write starts with.
  Directory fillDrive() => Directory('${file.path}.part')..createSync();

  Map<String, Object?> stored() =>
      jsonDecode(file.readAsStringSync()) as Map<String, Object?>;

  Future<AutoStartResult> start() => tryAutoStartEngine(
    repository: repository,
    settings: settings,
    mixSettings: mix,
  );

  Future<void> expectRefused() =>
      expectLater(settings.flush(), throwsA(isA<KeyValueStoreException>()));

  /// The app's actors over the running engine.
  Future<(AppRuntime, _Sessions)> startApp() async {
    final sessions = _Sessions();
    registerFallbackValue(const SessionChains());
    registerFallbackValue(const SessionSettings());
    when(() => sessions.controls).thenReturn(SessionControls());
    when(() => sessions.bundlePathOf(any())).thenAnswer((_) async => '/test');
    when(sessions.listSessions).thenAnswer((_) async => []);
    when(sessions.newSessionId).thenAnswer((_) async => 'new');
    when(sessions.stopAudition).thenReturn(EngineResult.ok);
    when(() => sessions.releaseSessionId(any())).thenAnswer((_) async {});
    when(
      () => sessions.fingerprint(
        settings: any(named: 'settings'),
        chains: any(named: 'chains'),
      ),
    ).thenReturn('fp');
    when(
      () => sessions.editsFingerprint(
        settings: any(named: 'settings'),
        stopMuted: any(named: 'stopMuted'),
        chains: any(named: 'chains'),
      ),
    ).thenReturn('fp');
    final controllers = ControllerRepository(sources: const []);
    final midi = MidiDeviceRepository(
      captures: null,
      loadSavedDevice: settings.loadMidiDevice,
      saveSavedDevice: settings.saveMidiDevice,
    );
    final pedal = PedalRepository(FakePedalLink());
    final performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: engine,
      exportsRoot: () async => root.path,
    );
    final runtime = AppRuntime(
      guards: GuardRegistry(),
      repository: repository,
      settings: settings,
      mix: mix,
      controllers: controllers,
      midiDevices: midi,
      pedal: pedal,
      performance: performance,
      sessions: sessions,
      storage: StorageRepository(
        guards: GuardRegistry(),
        client: const UnsupportedUsbStorageClient(),
        exportsRoot: () async => root.path,
        volumeSpace: performance.volumeSpace,
        storageIo: const NativeStorageIo(),
      ),
      backing: testBackingRepository(),
      updates: UpdateRepository(backend: const UnsupportedPlatformBackend()),
    );
    addTearDown(() async {
      await runtime.close();
      await pedal.dispose();
      await midi.dispose();
      await controllers.dispose();
      performance.dispose();
    });
    await runtime.start();
    return (runtime, sessions);
  }

  test('the first start plays, and is saved once there is room', () async {
    final full = fillDrive();

    expect((await start()).started, isTrue);
    expect(engine.stopCalls, 0);
    await expectRefused();
    expect(file.existsSync(), isFalse);

    full.deleteSync();
    await settings.flush();
    expect(
      stored().keys.where((key) => key.startsWith('audio.')),
      hasLength(7),
    );
  });

  test('a start that moves old settings finds them all', () async {
    file.writeAsStringSync(
      jsonEncode({
        'audio.sample_rate': 48000,
        'audio.buffer_frames': 128,
        'audio.monitor_input': true,
        'monitor_input.1': 1,
        'monitor_input_dry.1': 2,
        'output_enabled.1': false,
        'looper.default_mode': 'mute',
        'pedal.long_press_ms': 1000,
      }),
    );
    final before = file.readAsBytesSync();
    final full = fillDrive();

    await runMonitorMigration(settings);
    expect((await start()).started, isTrue);
    expect(engine.outputEnabled[1], isFalse);
    final (runtime, _) = await startApp();
    await runtime.control.load();
    expect(runtime.control.state.pedalSetupUnavailable, isFalse);
    expect(runtime.control.state.retiredBootMode, isNotNull);
    expect(engine.stopCalls, 0);
    await expectRefused();
    expect(file.readAsBytesSync(), before);

    full.deleteSync();
    await settings.flush();
    expect(stored(), containsPair('monitor_out.1', 3));
    expect(stored().keys, isNot(contains('monitor_input.1')));
    expect(stored().keys, isNot(contains('output_enabled.1')));
    expect(stored().keys, isNot(contains('looper.default_mode')));
  });

  test('a fader is heard at once, and its last place saved', () async {
    await start();
    await settings.flush();
    final full = fillDrive();

    for (final level in [0.8, 0.6, 0.3]) {
      expect((await mix.setTrackVolume(level)).isOk, isTrue);
      expect(repository.mixSettingsSnapshot.trackLevels[0], level);
    }
    await expectRefused();
    expect(mix.recoveryRequired, isFalse);
    expect(engine.stopCalls, 0);

    full.deleteSync();
    await settings.flush();
    final reopened = SettingsRepository(
      store: JsonFileKeyValueStore(
        directory: () async => root,
        syncDirectory: (_) async {},
        log: (_) {},
      ),
    );
    final saved = await reopened.loadMixSettings(
      repository.state.status.deviceName,
    );
    expect(saved.trackLevels[0], 0.3);
  });

  test('a fader does not wait for a drive that hangs', () async {
    await start();
    hung = Completer();
    final saved = settings.saveTunerReferenceHz(442);
    await held.future;

    final moved = mix.setTrackVolume(0.3);
    expect((await moved.timeout(const Duration(seconds: 1))).isOk, isTrue);

    // The folder goes with the test, so its writes end first.
    hung!.complete();
    await saved;
    await settings.flush();
  });

  test('a session opens and plays', () async {
    await start();
    final (runtime, sessions) = await startApp();
    await settings.flush();
    when(() => sessions.open(any(), liveSettings: any(named: 'liveSettings')))
        .thenAnswer(
          (_) async => (
            bundle: (
              session: const Session(
                sampleRate: 48000,
                channels: 1,
                baseLengthFrames: 0,
                tracks: [],
                trackNames: {1: 'Bass'},
              ),
              heardStems: const <(int, int), List<Float32List>>{},
              laneStems: const <(int, int), List<Float32List>>{},
            ),
            conversion: null,
          ),
        );
    final full = fillDrive();

    await runtime.session.open('Incoming');

    expect(runtime.session.state.outcome, SessionOutcome.loaded);
    expect(runtime.session.state.bootRecoveryRequired, isFalse);
    expect(runtime.tracks.state.given, {1: 'Bass'});
    expect(engine.stopCalls, 0);

    full.deleteSync();
    await settings.flush();
    expect(await settings.loadTrackNames(), {1: 'Bass'});
    expect(stored().values, contains('{"1":"Bass"}'));
  });

  group('Segno goes off', () {
    test('on a full drive', () async {
      await start();
      final (runtime, _) = await startApp();
      await settings.flush();
      fillDrive();
      await mix.setTrackVolume(0.3);

      await runtime.prepareShutdown(retry: false);
      expect(engine.stopCalls, 0);
    });

    test('on a drive that hangs, after a moment', () async {
      await start();
      final (runtime, _) = await startApp();
      await settings.flush();
      hung = Completer();
      await mix.setTrackVolume(0.3);

      final watch = Stopwatch()..start();
      await runtime.prepareShutdown(retry: false);
      expect(
        watch.elapsed,
        lessThan(AppRuntime.settingsWriteLimit + const Duration(seconds: 1)),
      );
      hung!.complete();
      await settings.flush();
    });

    test('with the last change saved', () async {
      await start();
      final (runtime, _) = await startApp();
      await runtime.tracks.rename(0, 'Last');
      await runtime.prepareShutdown(retry: false);
      expect(stored().values, contains('{"0":"Last"}'));
    });
  });
}
