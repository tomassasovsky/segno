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
import 'package:segno/appliance/cubit/visible_area_cubit.dart';
import 'package:segno/control/binding/fx_footswitches.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/track_rename_result.dart';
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
      hasLength(8),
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
    final saved = settings.saveConsoleName('1', 'Stage');
    await held.future;

    final moved = mix.setTrackVolume(0.3);
    expect((await moved.timeout(const Duration(seconds: 1))).isOk, isTrue);

    // The folder goes with the test, so its writes end first.
    hung!.complete();
    await saved;
    await settings.flush();
  });

  for (final (name, stopDrive) in [
    ('takes nothing', () => fillDrive().deleteSync),
    ('hangs', () => (hung = Completer<void>()).complete),
  ]) {
    group('on a drive that $name', () {
      // Shorter than the store waits for the drive.
      Future<T> atOnce<T>(Future<T> change) =>
          change.timeout(const Duration(seconds: 1));

      const key = PedalBindingKey(button: PedalButton.track1, bank: 0);
      final bindings = PedalBindingSet([
        PedalBinding(
          key: key,
          target: const FxChainTarget(FxAddress(stage: FxStage.allTracks))
              .canonicalString(),
        ),
      ]);

      test('the first start loads the controls', () async {
        final restore = stopDrive();
        await start();
        final (runtime, _) = await startApp();
        await atOnce(runtime.control.load());
        expect(runtime.control.state.pedalSetupUnavailable, isFalse);
        restore();
        await settings.flush();
      });

      test('pedal bindings, colours and MIDI hold, and are saved once there '
          'is room', () async {
        await start();
        final (runtime, _) = await startApp();
        await settings.flush();
        final restore = stopDrive();
        final control = runtime.control;

        await atOnce(control.setGlobalBindings(bindings));
        control.changePedalColours(
          (colours) => colours.withColour(
            PedalButton.stop,
            const PedalColor(34, 211, 238),
          ),
        );
        await pumpEventQueue();
        final midi = await atOnce(
          control.setMidiControlEnabled(enabled: false),
        );

        expect(control.state.globalBindings, bindings);
        expect(
          control.state.pedalSetup.colours.of(PedalButton.stop),
          const PedalColor(34, 211, 238),
        );
        expect(midi.saved, isTrue);
        expect(control.state.midiControlEnabled, isFalse);

        final setup = control.state.pedalSetup;
        restore();
        await settings.flush();
        final reopened = SettingsRepository(
          store: JsonFileKeyValueStore(
            directory: () async => root,
            syncDirectory: (_) async {},
            log: (_) {},
          ),
        );
        expect(await reopened.loadPedalBindings(), bindings.encode());
        expect(await reopened.loadPedalSetup(), setup.encode());
        expect(
          await reopened.loadMidiConfiguration(),
          contains('"enabled":false'),
        );
      });

      // The two saves of the pedalboard, in its order.
      test(
        'an effect moved from a jack to a pedal is on that pedal only',
        () async {
          await start();
          final (runtime, _) = await startApp();
          final control = runtime.control;
          FxFootswitches now() => FxFootswitches(
            control.state.globalBindings,
            control.state.pedalSetup.external,
          );
          Future<void> jacks(FxFootswitches next) => control.changePedalSetup(
            (setup) => setup.copyWith(external: next.external),
          );
          const target = FxChainTarget(FxAddress(stage: FxStage.allTracks));
          const jack = JackFootswitch(PedalCtrlJack.ctrl1, 0);
          const pedal = ConsoleFootswitch(key);
          await jacks(now().moved(target, jack));
          expect(now().of(target), [jack]);
          await settings.flush();
          final restore = stopDrive();

          final next = now().moved(target, pedal);
          await atOnce(control.setGlobalBindings(next.bindings));
          await atOnce(jacks(next));
          expect(now().of(target), [pedal]);
          restore();
          await settings.flush();
        },
      );

      test('the visible area can be put back', () async {
        const old = (left: 3, top: 0, right: 0, bottom: 0);
        await settings.saveVisibleArea(DisplayRole.main, old);
        final areas = VisibleAreaCubit(settings: settings);
        addTearDown(areas.close);
        await areas.load();
        const next = (left: 9, top: 0, right: 0, bottom: 0);
        await areas.keep(DisplayRole.main, next);
        final restore = stopDrive();

        await atOnce(areas.putBack(DisplayRole.main, old));
        expect(areas.state.main, old);
        expect(await settings.loadVisibleArea(DisplayRole.main), old);
        restore();
        await settings.flush();
      });

      test('Segno goes off with a MIDI save made just before', () async {
        await start();
        final (runtime, _) = await startApp();
        await settings.flush();
        final restore = stopDrive();
        final saved = runtime.control.setMidiControlEnabled(enabled: false);

        final watch = Stopwatch()..start();
        await runtime.prepareShutdown(retry: false);
        expect(
          watch.elapsed,
          lessThan(AppRuntime.settingsWriteLimit + const Duration(seconds: 1)),
        );
        await saved;
        restore();
        await settings.flush();
      });
    });
  }

  test('a track rename is refused, and the old name stays once there is room '
      '(SEG-152)', () async {
    final tracks = TracksCubit(settings: settings);
    addTearDown(tracks.close);
    await tracks.rename(0, 'Vox');
    final full = fillDrive();

    final results = <TrackRenameResult>[];
    await tracks.rename(0, 'Bass', onResult: results.add);
    expect(results, [TrackRenameResult.failed]);
    expect(tracks.state.given, {0: 'Vox'});
    expect(await settings.loadTrackNames(), {0: 'Vox'});

    full.deleteSync();
    await settings.flush();
    expect(stored().values, contains('{"0":"Vox"}'));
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
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: const <(int, int), List<RecordedAudio>>{},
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
