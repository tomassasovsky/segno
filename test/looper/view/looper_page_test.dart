import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:controller_repository/controller_repository.dart';
import 'package:cpu_load_repository/cpu_load_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/settings_mix_persistence.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/playback_settings.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/settings_owners.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/pedal/pedal.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/session/application/session_settings_coordinator.dart';
import 'package:segno/session/session.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/test_log.dart';

class _MockPedalCubit extends MockCubit<PedalState> implements PedalCubit;

class _MockAudioSetupCubit extends MockCubit<AudioSetupState>
    implements AudioSetupCubit;

void main() {
  group('LooperPage', () {
    testWidgets('uses the shared track owner and renders the Tracks view', (
      tester,
    ) async {
      final repository = LooperRepository(
        engine: FakeAudioEngine(),
        ticker: const Stream<void>.empty(),
      );
      final controllerRepository = ControllerRepository(sources: const []);
      final sessionRepository = SessionRepository(
        guards: GuardRegistry(),
        engine: FakeAudioEngine(),
        syncDirectory: (_) {},
      );
      final performanceRepository = PerformanceRepository(
        bootId: () => '',
        storageIo: NativeStorageIo.new,
        guards: GuardRegistry(),
        engine: FakeAudioEngine(),
        exportsRoot: () async => '.',
      );
      final settings = SettingsRepository(store: FakeKeyValueStore());
      final fxPersistence = FxChainPersistence(looper: repository);
      final mixSettings = testMixSettings(repository, settings: settings);
      final mixPersistence = SettingsMixPersistence(settings);
      final sessionControls = SessionControls();
      final tempo = TempoSettings(
        log: silentLog,
        repository: repository,
        settings: settings,
      );
      await tempo.load();
      addTearDown(() => unawaited(tempo.close()));
      final playback = PlaybackSettings(
        log: silentLog,
        repository: repository,
        settings: settings,
      );
      await playback.load();
      addTearDown(() => unawaited(playback.close()));
      final recordOptions = RecordSettings(
        log: silentLog,
        repository: repository,
        settings: settings,
      );
      await recordOptions.load();
      addTearDown(() => unawaited(recordOptions.close()));
      final timing = RecordTimingSettings(
        log: silentLog,
        repository: repository,
        settings: settings,
      );
      await timing.load();
      final fade = FadeSettings(
        log: silentLog,
        repository: repository,
        settings: settings,
        blocked: () => false,
        sessionBlocked: () => false,
      );
      await fade.load();
      addTearDown(() async {
        // Complete the fake-clock stream before awaiting the real close.
        final closed = fade.close();
        await tester.pump();
        await closed;
      });
      addTearDown(() => unawaited(timing.close()));
      final pedal = _MockPedalCubit();
      when(() => pedal.state).thenReturn(const PedalState());
      whenListen(
        pedal,
        const Stream<PedalState>.empty(),
        initialState: const PedalState(),
      );
      // The device-lost banner inside the Tracks view reads the audio
      // setup cubit (#453); app-wide in the real shell, above this page.
      final audioSetup = _MockAudioSetupCubit();
      whenListen(
        audioSetup,
        const Stream<AudioSetupState>.empty(),
        initialState: const AudioSetupState(),
      );
      addTearDown(repository.dispose);
      addTearDown(controllerRepository.dispose);

      await tester.pumpApp(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider<InstrumentRepository>.value(
              value: stageMenuInstruments(),
            ),
            RepositoryProvider<MidiDeviceRepository>.value(
              value: stageMenuMidi(),
            ),

            RepositoryProvider.value(value: repository),
            RepositoryProvider<CpuLoadRepository>.value(
              value: const CpuLoadRepository.unsupported(),
            ),
            RepositoryProvider.value(value: timing),
            RepositoryProvider.value(value: recordOptions),
            RepositoryProvider.value(value: tempo),
            RepositoryProvider.value(value: playback),
            RepositoryProvider.value(value: controllerRepository),
            RepositoryProvider.value(value: sessionRepository),
            RepositoryProvider.value(value: performanceRepository),
            RepositoryProvider.value(value: settings),
            RepositoryProvider.value(value: mixSettings),
            RepositoryProvider.value(value: fxPersistence),
            RepositoryProvider<MixSettingsPersistence>.value(
              value: mixPersistence,
            ),
          ],
          child: MultiBlocProvider(
            providers: [
              BlocProvider(create: (_) => StageEditCubit()),
              BlocProvider<LooperBloc>(
                create: (_) => LooperBloc(
                  repository: repository,
                  settings: settings,
                  mixSettings: mixSettings,
                  fxPersistence: fxPersistence,
                ),
              ),
              BlocProvider<TempoCubit>(
                create: (_) => TempoCubit(settings: tempo),
              ),
              BlocProvider<PlaybackOptionsCubit>(
                create: (_) => PlaybackOptionsCubit(settings: playback),
              ),
              BlocProvider<RecordOptionsCubit>(
                create: (_) => RecordOptionsCubit(settings: recordOptions),
              ),
              BlocProvider<RecordTimingCubit>(
                create: (_) => RecordTimingCubit(settings: timing),
              ),
              BlocProvider<AppearanceCubit>(
                create: (_) => AppearanceCubit(settings: settings),
              ),
              BlocProvider<TracksCubit>(
                create: (_) => TracksCubit(settings: settings),
              ),
              // The Tracks view reads the shared control overlay + intents —
              // created by the providers (as in the app wiring) so disposal
              // happens with the tree, not in an awaited teardown.
              BlocProvider<ControlCubit>(
                create: (_) {
                  final ownedFade = testFadeSettings();
                  return ControlCubit(
                    log: silentLog,
                    fxPersistence: fxPersistence,
                    looper: repository,
                    mixSettings: mixSettings,
                    pedal: PedalRepository(NoopPedalLink()),
                    settings: settings,
                    performance: performanceRepository,
                    fadeSettings: ownedFade,
                    ownedValues: OwnedValuePort(
                      looper: repository,
                      clickVolume: tempo.clickVolumeControl,
                      clickMode: tempo.clickModeControl,
                      recordStart: tempo.recordStartControl,
                      decay: playback.decayControl,
                      oneShot: playback.oneShotControl,
                      recordLength: recordOptions,
                      recordTiming: timing,
                      fade: ownedFade,
                    ),
                    tunerSettings: TunerSettings(settings: settings),
                    sessions: sessionControls,
                  );
                },
              ),
              BlocProvider(
                create: (context) => SessionCubit(
                  log: silentLog,
                  guards: GuardRegistry(),
                  settings: context.read<SettingsRepository>(),
                  repository: sessionRepository,
                  looper: repository,
                  performance: performanceRepository,
                  mixSettings: mixSettings,
                  fxPersistence: fxPersistence,
                  mixPersistence: mixPersistence,
                  captureSettings: SessionSettingsCoordinator(
                    fade: fade,
                    looper: repository,
                    mix: mixSettings,
                    fx: fxPersistence,
                    owners: SettingsOwners([
                      ...tempo.owners,
                      ...playback.owners,
                      ...recordOptions.owners,
                      ...timing.owners,
                      ...fade.owners,
                    ]),
                    tempo: tempo,
                    playback: playback,
                    record: recordOptions,
                    timing: timing,
                  ),
                  controls: sessionControls,
                ),
              ),
              BlocProvider<PedalCubit>.value(value: pedal),
              // App-wide in the real shell, above this page. The tray now
              // opens on Signal — the pen's rail has no "Controls" landing
              // face — and the tray builds its face whether or not it is
              // open, so the page's own test carries them too.
              BlocProvider<InputsCubit>(
                create: (_) =>
                    InputsCubit(settings: settings, repository: repository),
              ),
              BlocProvider<MonitorCubit>(
                create: (_) => MonitorCubit(
                  fxPersistence: fxPersistence,
                  mixSettings: mixSettings,
                  repository: repository,
                  settings: settings,
                ),
              ),
              BlocProvider<PerformanceRecorderCubit>(
                create: (_) => PerformanceRecorderCubit(
                  performance: performanceRepository,
                ),
              ),
              BlocProvider<AudioSetupCubit>.value(value: audioSetup),
              BlocProvider<BackingCubit>.value(value: stageBacking()),
              BlocProvider<BackingMixCubit>.value(value: stageBackingMix()),
            ],
            child: RepositoryProvider(
              create: (_) => SavedNoticeHold(),
              child: const LooperPage(),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(TracksView), findsOneWidget);
    });
  });
}
