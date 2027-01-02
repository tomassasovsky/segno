@Tags(['screenshots'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:audio_values/audio_values.dart' show mixerTravelFor;
import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/external_feedback_notices.dart';
import 'package:segno/app/fx_catalogue_bundle.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/output_fault_notice.dart';
import 'package:segno/app/view/use_in_loop_notices.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/backing/model/backing_mix.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/common/reorder_grip.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/external_feedback.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/control/model/foot_sessions.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/fx_edits.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/record_timing.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/view/fx/fx_library_additions.dart';
import 'package:segno/looper/view/shortcuts_help_sheet.dart';
import 'package:segno/looper/view/stage_backing_panel.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:segno/looper/view/tracks_commands.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/pedal/pedal.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/session/session.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno/tuner/cubit/tuner_cubit.dart';
import 'package:segno/tuner/pitch.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/notice_copies.dart';
import '../helpers/test_log.dart';
import '../helpers/text_fit.dart' show loadBundledFonts;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockSessionRepository extends Mock implements SessionRepository;

class _MockPerformanceRecorderCubit extends MockCubit<PerformanceRecorderState>
    implements PerformanceRecorderCubit;

/// A performance repository whose capture status a scene sets, so the
/// Control owner's armed LED follows the recorder the scene shows.
class _ScenePerformance extends PerformanceRepository {
  new()
    : super(
        guards: GuardRegistry(),
        engine: FakeAudioEngine(),
        exportsRoot: () async => '.',
        storageIo: NativeStorageIo.new,
        bootId: () => '',
      );

  final status = StreamController<PerformanceCaptureStatus>.broadcast();

  @override
  Stream<PerformanceCaptureStatus> get captureStatus async* {
    yield PerformanceCaptureStatus.idle;
    yield* status.stream;
  }
}

class _MockAudioSetupCubit extends MockCubit<AudioSetupState>
    implements AudioSetupCubit;

class _MockPedalCubit extends MockCubit<PedalState> implements PedalCubit;

class _MockTunerCubit extends MockCubit<TunerState> implements TunerCubit;

class _MockTempoCubit extends MockCubit<TempoState> implements TempoCubit;

class _MockRecordTimingCubit extends MockCubit<RecordTimingState>
    implements RecordTimingCubit;

/// The band's start rule reads the default record timing (SEG-228).
RecordTimingCubit _recordTiming() {
  final cubit = _MockRecordTimingCubit();
  whenListen(
    cubit,
    const Stream<RecordTimingState>.empty(),
    initialState: const RecordTimingState(
      defaultTiming: RecordTiming.bar,
      recordTimingReady: true,
    ),
  );
  return cubit;
}

class _MockInputsCubit extends MockCubit<InputsState> implements InputsCubit;

/// A session name longer than the band has room for.
const _longSession =
    'Saturday evening at the harbour, second set, slow version in D minor';

/// Manual generator for the console main-window decal (the artwork on the 16"
/// panel in the Fusion "Segno console (populated)" doc). Renders [TracksView]
/// exactly as the physical console shows it and captures a 1920x1080 golden.
///
/// Render it with:
///
///   flutter test --tags screenshots \
///     --update-goldens test/screenshots/tracks_screenshots_test.dart
void main() {
  /// The instruments the scene's rig has.
  var played = const <Instrument>[];
  late InstrumentRepository instruments;
  setUp(() => played = const []);

  late MixSettingsCoordinator mixSettings;
  late FxChainPersistence fxPersistence;

  /// The edit panel's cubit (SEG-233), which a scene opens.
  late StageEditCubit stageEdits;

  /// The factory catalogue, read from the bundle once.
  var catalogue = FxCatalogue.empty;

  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
    await loadFxStompArt();
    catalogue = await FxCatalogueRepository(
      source: AssetBundleFxCatalogueSource(rootBundle),
    ).catalogue();
  });

  late LooperBloc bloc;
  late TracksCubit tracks;
  late AppearanceCubit appearance;
  late ControlCubit control;
  late LooperRepository repository;

  /// Announces a whole new rig to the cubits that read it, as a session load
  /// does.
  late StreamController<void> rigReplaced;
  late SettingsRepository settings;
  late SessionCubit session;
  late SessionRepository sessionRepository;
  late _ScenePerformance performance;
  late PerformanceRecorderCubit performanceRecorder;
  late BackingCubit backing;
  late BackingMixCubit backingMix;
  late AudioSetupCubit audioSetup;
  late NoticesCubit notices;
  late FadeSettings fade;

  // The reading the Tuner face draws, and input names for its scenes; reset
  // for every test in setUp.
  var tunerReading = const TunerState();
  Map<int, String>? inputNames;

  // The count-in and click the footer names and the tempo panel selects
  // (SEG-194); reset for every test in setUp.
  const loadedTempo = TempoState(
    countInBars: 1,
    recordStartReady: true,
    clickMode: ClickMode.rec,
    clickModeReady: true,
  );
  var tempoState = loadedTempo;

  setUp(() {
    notices = NoticesCubit();
    addTearDown(notices.close);
    stageEdits = StageEditCubit();
    addTearDown(stageEdits.close);
    tunerReading = const TunerState();
    inputNames = null;
    tempoState = loadedTempo;
    settings = SettingsRepository(store: FakeKeyValueStore());
    bloc = _MockLooperBloc();
    // Nothing lost by default; the device-lost scene below re-stubs audio.
    audioSetup = _MockAudioSetupCubit();
    whenListen(
      audioSetup,
      const Stream<AudioSetupState>.empty(),
      initialState: const AudioSetupState(),
    );
    tracks = TracksCubit(settings: settings);
    appearance = AppearanceCubit(settings: settings);
    repository = _MockLooperRepository();
    registerFallbackValue(<FxControlReach>[]);
    registerFallbackValue(const FxAddress(stage: FxStage.track));
    registerFallbackValue(const SelectedRender(sources: {}));
    when(() => repository.fxReachFits(any())).thenReturn(true);
    // Live levels reach the meters apart from the state (#1301); a test sets
    // them with [levels].
    when(() => repository.meters).thenReturn(const MeterLevels());
    when(() => repository.meterLevels)
        .thenAnswer((_) => const Stream<MeterLevels>.empty());
    when(() => repository.playhead).thenReturn(const Playhead());
    when(() => repository.playheads)
        .thenAnswer((_) => const Stream<Playhead>.empty());
    when(() => repository.cancelArm(channel: any(named: 'channel')))
        .thenReturn(EngineResult.ok);
    when(() => repository.sessionRevision).thenReturn(0);
    when(() => repository.bounceRevision).thenReturn(0);
    when(() => repository.inputSetup).thenReturn(const InputSetup.empty());
    when(() => repository.laneCount(any())).thenAnswer((call) {
      final channel = call.positionalArguments.first as int;
      return repository.state.tracks
              .where((track) => track.channel == channel)
              .firstOrNull
              ?.lanes
              .length ??
          0;
    });
    when(() => repository.fxReplayConfirmed).thenAnswer(
      (_) => const Stream<({int mixGeneration, int sessionRevision})>.empty(),
    );
    when(() => repository.readTrackWaveform(any())).thenReturn(Float32List(0));
    when(() => repository.state).thenReturn(const LooperState());
    when(() => repository.mixGeneration).thenReturn(0);
    when(() => repository.looperState)
        .thenAnswer((_) => const Stream<LooperState>.empty());
    when(() => repository.allLaneChains()).thenReturn(const {});
    when(() => repository.allTrackChains()).thenReturn(const {});
    when(() => repository.allTracksEffects).thenReturn(const []);
    when(() => repository.outputEffects(any())).thenReturn(const []);
    when(() => repository.mixSettingsSnapshot)
        .thenReturn(MixSettingsSnapshot());
    when(() => repository.masterGain).thenReturn(1);
    when(() => repository.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    fade = FadeSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
      blocked: () => false,
      sessionBlocked: () => false,
    );
    // The tray's Signal face reads these through `MonitorCubit`. A bare mock
    // returns null for each and the cubit dies in its constructor.
    when(() => repository.mixChanges).thenAnswer((_) => const Stream.empty());
    when(() => repository.trackPans).thenReturn(const {});
    when(() => repository.inputSetup).thenReturn(const InputSetup.empty());
    when(() => repository.monitorChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => repository.monitorParamChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => repository.allMonitors()).thenReturn(const {});
    when(() => repository.monitorEffects(any())).thenReturn(const []);
    when(() => repository.inputChainRests(any())).thenReturn(false);
    when(() => repository.looperState)
        .thenAnswer((_) => const Stream<LooperState>.empty());
    rigReplaced = StreamController<void>.broadcast(sync: true);
    when(() => repository.rigReplaced).thenAnswer((_) => rigReplaced.stream);
    when(() => repository.allLaneChains()).thenReturn(const {});
    when(() => repository.allTrackChains()).thenReturn(const {});
    when(() => repository.allTracksEffects).thenReturn(const []);
    when(() => repository.outputEffects(any())).thenReturn(const []);
    when(() => repository.mixSettingsSnapshot)
        .thenReturn(MixSettingsSnapshot());
    when(() => repository.masterGain).thenReturn(1);
    when(() => repository.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    final pedalRepo = PedalRepository(NoopPedalLink());
    addTearDown(pedalRepo.dispose);
    performance = _ScenePerformance();
    addTearDown(performance.status.close);
    fxPersistence = FxChainPersistence(looper: repository);
    mixSettings = testMixSettings(repository, settings: settings);
    addTearDown(() => unawaited(mixSettings.close()));
    control = ControlCubit(
      sessions: SessionControls(),
      log: silentLog,
      fxPersistence: fxPersistence,
      looper: repository,
      mixSettings: mixSettings,
      pedal: pedalRepo,
      settings: settings,
      performance: performance,
      fadeSettings: fade,
      ownedValues: OwnedValuePort(
        looper: repository,
        clickVolume: FakeClickVolumeControl(),
        clickMode: FakeClickModeControl(),
        recordStart: FakeRecordStartControl(),
        decay: FakeDecayControl(),
        oneShot: FakeOneShotControl(),
        recordLength: FakeRecordLengthControl(),
        recordTiming: FakeRecordTimingControl(),
        fade: fade,
      ),
      tunerSettings: TunerSettings(settings: settings),
    );
    addTearDown(control.close);
    session = _MockSessionCubit();
    when(() => session.state).thenReturn(const SessionState());
    // The Sessions face's preview (#1921) reads a saved session from here.
    sessionRepository = _MockSessionRepository();
    performanceRecorder = _MockPerformanceRecorderCubit();
    backing = stageBacking();
    backingMix = stageBackingMix();
    when(() => performanceRecorder.state)
        .thenReturn(const PerformanceRecorderIdle());
  });

  void levels(MeterLevels levels) =>
      when(() => repository.meters).thenReturn(levels);

  /// Makes [state] and the chains stubbed so far the engine's truth.
  void seed(LooperState state) {
    when(() => bloc.state).thenReturn(state);
    when(() => repository.state).thenReturn(state);
    whenListen(bloc, const Stream<LooperState>.empty(), initialState: state);
    rigReplaced.add(null);
  }

  Future<void> pump(
    WidgetTester tester, {
    Locale? locale,
    bool animations = false,
    bool largeText = false,
    bool highContrast = false,
  }) async {
    final tuner = _MockTunerCubit();
    whenListen(
      tuner,
      const Stream<TunerState>.empty(),
      initialState: tunerReading,
    );
    // The console with its pedal board, as the boards draw it.
    final pedal = _MockPedalCubit();
    whenListen(
      pedal,
      const Stream<PedalState>.empty(),
      initialState: const PedalState(status: PedalLinkStatus.connected),
    );
    final tempo = _MockTempoCubit();
    when(tempo.clearTempo).thenAnswer((_) async => EngineResult.notReady);
    when(() => tempo.setTempo(any()))
        .thenAnswer((_) async => EngineResult.capacity);
    whenListen(
      tempo,
      const Stream<TempoState>.empty(),
      initialState: tempoState,
    );
    final names = inputNames;
    final namedInputs = names == null ? null : _MockInputsCubit();
    if (namedInputs != null) {
      whenListen(
        namedInputs,
        const Stream<InputsState>.empty(),
        initialState: InputsState(names: names!),
      );
    }
    // 16:9 at the panel's native 1920x1080 so the captured decal matches the
    // 344x194 (16:9) active area 1:1.
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        // Animations off, so a message is drawn whole and its time-left
        // line at its full width, the frame the design is checked against;
        // on for the frame-by-frame renders of the motion itself.
        builder: (context, child) => BlocProvider.value(
          value: notices,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: !animations,
              // Setup › Appearance › Text size › Large.
              textScaler: largeText ? const SmallTextScaler() : null,
            ),
            child: child!,
          ),
        ),
        debugShowCheckedModeBanner: false,
        locale: locale,
        theme: highContrast ? AppTheme.highContrast : AppTheme.neon,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MultiRepositoryProvider(
          providers: [
            RepositoryProvider<InstrumentRepository>.value(
              value: instruments = stageMenuInstruments(played),
            ),
            RepositoryProvider<MidiDeviceRepository>.value(
              value: stageMenuMidi(),
            ),

            RepositoryProvider<LooperRepository>.value(value: repository),
            RepositoryProvider<PerformanceRepository>.value(value: performance),
            // The top bar's CPU readout (#1307) at a steady figure.
            // Share the fixture the cubits already use so every reader sees
            // the same store.
            RepositoryProvider<SettingsRepository>.value(value: settings),
            RepositoryProvider<FadeSettings>.value(value: fade),
            RepositoryProvider<FxChainPersistence>.value(value: fxPersistence),
            RepositoryProvider(
              create: (_) => FxEdits(
                looper: repository,
                settings: settings,
                persistence: fxPersistence,
              ),
            ),
            RepositoryProvider<SessionRepository>.value(
              value: sessionRepository,
            ),
          ],
          child: MultiBlocProvider(
            providers: [
              BlocProvider<LooperBloc>.value(value: bloc),
              BlocProvider.value(value: stageEdits),
              BlocProvider(create: (_) => FxPresetsCubit(settings: settings)),
              BlocProvider(
                lazy: false,
                create: (_) => FxCatalogueCubit(
                  repository: TestFxCatalogue(loaded: catalogue),
                  log: silentLog,
                )..load(),
              ),
              BlocProvider(
                create: (_) =>
                    OutputsCubit(repository: repository, settings: settings),
              ),
              BlocProvider<TracksCubit>.value(value: tracks),
              BlocProvider<AppearanceCubit>.value(value: appearance),
              BlocProvider<ControlCubit>.value(value: control),
              BlocProvider<PedalCubit>.value(value: pedal),
              BlocProvider<FadeDurationsCubit>(
                create: (_) => FadeDurationsCubit(settings: fade),
              ),
              BlocProvider<SessionCubit>.value(value: session),
              BlocProvider<StorageCubit>.value(value: mockStorageCubit()),
              BlocProvider<BackingCubit>.value(value: backing),
              BlocProvider<BackingMixCubit>.value(value: backingMix),
              BlocProvider<PerformanceRecorderCubit>.value(
                value: performanceRecorder,
              ),
              // Console mode mounts the tray in the main window, and the tray
              // opens on Signal — whose input cards read both of these. Absent,
              // this whole test throws `ProviderNotFound` before it can draw,
              // which is how it rotted while it was console-gated.
              if (namedInputs != null)
                BlocProvider<InputsCubit>.value(value: namedInputs)
              else
                BlocProvider<InputsCubit>(
                  create: (_) =>
                      InputsCubit(settings: settings, repository: repository),
                ),
              BlocProvider<TunerCubit>.value(value: tuner),
              BlocProvider<TempoCubit>.value(value: tempo),
              BlocProvider<RecordTimingCubit>.value(value: _recordTiming()),
              BlocProvider<MonitorCubit>(
                create: (_) => MonitorCubit(
                  fxPersistence: fxPersistence,
                  mixSettings: mixSettings,
                  repository: repository,
                  settings: settings,
                ),
              ),
              // The device-lost banner and the not-running gate read the
              // audio setup cubit (#453).
              BlocProvider<AudioSetupCubit>.value(value: audioSetup),
            ],
            child: RepositoryProvider(
              create: (_) => SavedNoticeHold(),
              child: const TracksView(),
            ),
          ),
        ),
      ),
    );
    // Advance implicit animations to a steady state without pumpAndSettle
    // (the record/level meters may run a repeating ticker that never settles).
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  for (final scene in ['tracks', 'inputs', 'last_inputs', 'auto', 'spanish']) {
    testWidgets('Foot Mixer $scene accepted scene', (tester) async {
      seed(
        const LooperState(
          status: EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            inputChannels: 18,
            outputChannels: 2,
          ),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 48000, volume: .8),
            Track(
              channel: 1,
              state: TrackState.playing,
              lengthFrames: 48000,
              volume: .65,
              muted: true,
            ),
            Track(
              channel: 2,
              state: TrackState.playing,
              lengthFrames: 48000,
              volume: 1.1,
            ),
            Track(channel: 3),
          ],
        ),
      );
      when(repository.allMonitors).thenReturn({
        0: InputMonitor(
          input: 0,
          volume: scene == 'spanish' ? .98 : .75,
          mode: scene == 'auto' ? MonitorMode.auto : MonitorMode.on,
        ),
        1: InputMonitor(
          input: 1,
          volume: .85,
          mode: MonitorMode.on,
          muted: scene == 'spanish',
        ),
        for (var input = 2; input < 18; input++)
          input: InputMonitor(input: input, mode: MonitorMode.on),
      });
      control.setMode(InteractionMode.mixer);
      if (scene != 'tracks') {
        control.selectFootMixerDomain(FootMixerDomain.inputs);
      }
      if (scene == 'last_inputs') {
        for (var page = 0; page < 4; page++) {
          control.nextFootMixerPage();
        }
      }
      await pump(
        tester,
        locale: scene == 'spanish' ? const Locale('es') : null,
      );
      final context = tester.element(find.byType(TracksView));
      context.read<MonitorCubit>().projectFromRepository();
      await context.read<InputsCubit>().rename(0, 'Guitar');
      await context.read<InputsCubit>().rename(1, 'Vocal');
      await tester.pump();
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_mixer_$scene.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // The accepted Fade Pen frames (docs/design/fade-previews/pen on the
  // docs/design-program-2026-09 branch of segno-design): shared
  // Default, a track override, Bank B, and the Spanish strings.
  for (final scene in [
    'default',
    'custom',
    'bank',
    'spanish',
    'loop_colours',
    'loops',
    'loops_custom',
    'loops_spanish',
    'loops_spanish_large',
  ]) {
    testWidgets('Foot Fade $scene accepted scene', (tester) async {
      Track track(int channel, {bool faded = false}) => Track(
        channel: channel,
        state: TrackState.playing,
        lengthFrames: 48000,
        fade: faded ? const FadeImage(amount: 0, target: 0) : const FadeImage(),
      );
      seed(
        LooperState(
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            inputChannels: 2,
            outputChannels: 2,
          ),
          tracks: [
            track(0),
            track(1, faded: true),
            track(2),
            const Track(channel: 3),
            track(4, faded: true),
            track(5),
            track(6),
            const Track(channel: 7),
          ],
        ),
      );
      await tester.runAsync(() async {
        await settings.saveFadeDurations(
          FadeDurations(
            // SEG-192: the same page with its times in loop passes.
            unit: scene.startsWith('loops') ? FadeUnit.loops : FadeUnit.seconds,
            overrides: const {1: 8000, 4: 2000},
            passOverrides: const {1: 0.25, 4: 2},
          ),
        );
        await fade.load();
      });
      control.setMode(InteractionMode.fade);
      if (scene.endsWith('custom')) control.selectFootFadeTrackTime(1);
      if (scene == 'bank') control.browseBank(1);
      // SEG-231: Appearance › Foot mode colours › Loop colours.
      if (scene == 'loop_colours') {
        await appearance.choose(
          appearance.state.copyWith(
            footModeColours: FootModeColours.loopColours,
          ),
        );
      }
      await pump(
        tester,
        locale: scene.contains('spanish') ? const Locale('es') : null,
        largeText: scene.endsWith('large'),
      );
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_fade_$scene.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // The accepted Reverse Pen frames (segno-ui.pen 13 Performance · Reverse):
  // playback direction, Bank B, an empty loop, and the Spanish strings.
  for (final scene in ['default', 'bank', 'empty', 'spanish']) {
    testWidgets('Foot Reverse $scene accepted scene', (tester) async {
      Track track(int channel, {bool reversed = false}) => Track(
        channel: channel,
        state: TrackState.playing,
        lengthFrames: 48000,
        reversed: reversed,
      );
      seed(
        LooperState(
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            inputChannels: 2,
            outputChannels: 2,
          ),
          tracks: scene == 'empty'
              ? [
                  for (var channel = 0; channel < 8; channel++)
                    Track(channel: channel),
                ]
              : [
                  track(0),
                  track(1, reversed: true),
                  track(2),
                  const Track(channel: 3),
                  track(4, reversed: true),
                  track(5),
                  track(6),
                  const Track(channel: 7),
                ],
        ),
      );
      control.setMode(InteractionMode.reverse);
      if (scene == 'bank') control.browseBank(1);
      await pump(
        tester,
        locale: scene == 'spanish' ? const Locale('es') : null,
      );
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_reverse_$scene.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // Speed in the track columns (SEG-277): each factor, an empty rig,
  // Loop colours, and the Spanish words.
  for (final (scene, speed, locale) in [
    ('half', SpeedFactor.half, 'en'),
    ('normal', SpeedFactor.normal, 'en'),
    ('twice', SpeedFactor.twice, 'en'),
    ('fourfold', SpeedFactor.fourfold, 'en'),
    ('eightfold', SpeedFactor.eightfold, 'en'),
    ('empty', SpeedFactor.normal, 'en'),
    ('loop_colours', SpeedFactor.twice, 'en'),
    ('loop_colours_normal', SpeedFactor.normal, 'en'),
    ('half', SpeedFactor.half, 'es'),
    ('normal', SpeedFactor.normal, 'es'),
    ('empty', SpeedFactor.normal, 'es'),
  ]) {
    testWidgets('Foot Speed $scene scene, $locale', (tester) async {
      Track track(int channel, TrackState state) =>
          Track(channel: channel, state: state, lengthFrames: 192000);
      seed(
        LooperState(
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          transport: scene == 'empty'
              ? const TransportState()
              : const TransportState(
                  tempoBpm: 120,
                  masterLengthFrames: 96000 * 2,
                  loopBars: 2,
                ),
          speed: speed,
          tracks: scene == 'empty'
              ? [
                  for (var channel = 0; channel < 8; channel++)
                    Track(channel: channel),
                ]
              : [
                  track(0, TrackState.playing),
                  track(1, TrackState.playing),
                  track(2, TrackState.stopped),
                  const Track(channel: 3),
                ],
        ),
      );
      if (scene.startsWith('loop_colours')) {
        await appearance.choose(
          appearance.state.copyWith(
            footModeColours: FootModeColours.loopColours,
          ),
        );
      }
      if (scene != 'empty') {
        levels(
          const MeterLevels(
            tracks: [TrackLevels(peak: 0.7), TrackLevels(peak: 0.45)],
          ),
        );
      }
      control.setMode(InteractionMode.speed);
      await pump(tester, locale: Locale(locale));
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_speed_${scene}_$locale.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // Tempo in the track columns (SEG-293): a tempo with the click and the
  // count-in on, none, locked, a clock's, the limit, the audio stopped, Loop
  // colours, Large text, and the Spanish words.
  for (final (scene, locale) in [
    ('playing', 'en'),
    ('empty', 'en'),
    ('locked', 'en'),
    ('clock', 'en'),
    ('limit', 'en'),
    ('stopped', 'en'),
    ('loop_colours', 'en'),
    ('beat', 'en'),
    ('beat_loop_colours', 'en'),
    ('large', 'en'),
    ('playing', 'es'),
    ('empty', 'es'),
    ('locked', 'es'),
    ('large', 'es'),
  ]) {
    testWidgets('Foot Tempo $scene scene, $locale', (tester) async {
      Track track(int channel, TrackState state) =>
          Track(channel: channel, state: state, lengthFrames: 192000);
      final empty = scene == 'empty';
      final locked = scene == 'locked';
      tempoState = TempoState(
        recordStartReady: true,
        clickModeReady: true,
        recordStartCaptureLocked: locked,
        clickModeCaptureLocked: locked,
      );
      seed(
        LooperState(
          status: scene == 'stopped'
              ? const EngineStatus(sampleRate: 48000)
              : const EngineStatus(
                  isConnected: true,
                  devicePresent: true,
                  deviceName: 'Segno',
                  sampleRate: 48000,
                  inputChannels: 2,
                  outputChannels: 2,
                ),
          tempoFollow: locked ? TempoFollowState.busy : TempoFollowState.free,
          transport: empty
              ? const TransportState()
              : TransportState(
                  tempoBpm: scene == 'limit' ? 300 : 128.47,
                  tempoSource: scene == 'clock'
                      ? TempoSource.external
                      : TempoSource.manual,
                  masterLengthFrames: 96000 * 2,
                  loopBars: 2,
                  clickMode: ClickMode.recFirst,
                  countInBars: 2,
                ),
          tracks: empty
              ? [
                  for (var channel = 0; channel < 8; channel++)
                    Track(channel: channel),
                ]
              : [
                  track(0, TrackState.playing),
                  track(1, TrackState.playing),
                  if (locked)
                    const Track(channel: 2, state: TrackState.recording)
                  else
                    track(2, TrackState.stopped),
                  const Track(channel: 3),
                ],
        ),
      );
      if (scene.endsWith('loop_colours')) {
        await appearance.choose(
          appearance.state.copyWith(
            footModeColours: FootModeColours.loopColours,
          ),
        );
      }
      if (!empty) {
        levels(
          const MeterLevels(
            tracks: [TrackLevels(peak: 0.7), TrackLevels(peak: 0.45)],
          ),
        );
      }
      control.setMode(InteractionMode.tempo);
      await pump(
        tester,
        locale: Locale(locale),
        animations: scene.startsWith('beat'),
        largeText: scene == 'large',
      );
      if (scene.startsWith('beat')) {
        double flash() => tester
            .widget<FadeTransition>(find.byKey(const Key('beat_flash')))
            .opacity
            .value;
        for (var i = 0; i < 40 && flash() < 0.5; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(flash(), greaterThanOrEqualTo(0.5));
      }
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_tempo_${scene}_$locale.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // The foot Bounce (SEG-64): each step, what holds it back, what the result
  // leaves out, and the Spanish strings.
  for (final scene in [
    'sources',
    'sources_empty',
    'sources_other_bank',
    'sources_length',
    'sources_loop_colours',
    'sources_never_line_up',
    'sources_never_line_up_spanish',
    'sources_too_long',
    'sources_left_out',
    'sources_spanish',
    'destination',
    'destination_chosen',
    'destination_replace',
    'destination_recording',
    'destination_spanish',
    'bouncing',
    'done',
    'undone',
    'undone_loop_colours',
    'done_spanish',
  ]) {
    testWidgets('Foot Bounce $scene', (tester) async {
      Track track(int channel, {TrackState state = TrackState.playing}) =>
          Track(
            channel: channel,
            state: state,
            lengthFrames: 48000,
            transpose: scene == 'sources_left_out' && channel == 1
                ? (stored: 3, effective: 3)
                : (stored: 0, effective: 0),
          );
      final undone = scene.startsWith('undone');
      final done = scene.startsWith('done') || undone;
      seed(
        LooperState(
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          transport: const TransportState(
            tempoBpm: 120,
            tempoSource: TempoSource.manual,
          ),
          tracks: [
            track(0),
            track(1),
            track(
              2,
              state: scene == 'destination_recording'
                  ? TrackState.recording
                  : TrackState.playing,
            ),
            if (done && !undone) track(3) else const Track(channel: 3),
            track(4),
            for (final channel in [5, 6, 7]) Track(channel: channel),
          ],
        ),
      );
      levels(
        MeterLevels(
          tracks: [
            const TrackLevels(peak: 0.5),
            const TrackLevels(peak: 0.3),
            const TrackLevels(peak: 0.6),
            TrackLevels(peak: done && !undone ? 0.55 : 0),
            const TrackLevels(peak: 0.4),
          ],
        ),
      );
      final refusal = switch (scene) {
        'sources_never_line_up' ||
        'sources_never_line_up_spanish' => EngineResult.noCommonCycle,
        'sources_too_long' => EngineResult.capacity,
        _ => EngineResult.ok,
      };
      when(() => repository.measureBounce(any())).thenAnswer((call) {
        final render = call.positionalArguments.single as SelectedRender;
        // Each source alone has a cycle.
        final result = render.sources.length == 1 ? EngineResult.ok : refusal;
        final bars = render.lengthBars ?? 12;
        return (
          result: result,
          plan: result.isOk
              ? SelectedRenderPlan(
                  frames: bars * 96000,
                  seconds: bars * 2,
                  commonCycle: render.lengthBars == null,
                  beats: bars * 4,
                  bars: bars.toDouble(),
                  pluginTracks: scene == 'sources_left_out' ? {0} : const {},
                  fadedTracks: scene == 'sources_left_out' ? {4} : const {},
                )
              : null,
        );
      });
      final progress = StreamController<RenderProgress>(sync: true);
      final outcome = Completer<BounceOutcome>();
      when(
        () => repository.bounce(
          any(),
          destination: any(named: 'destination'),
          keepSources: any(named: 'keepSources'),
        ),
      ).thenReturn((
        result: EngineResult.ok,
        run: BounceRun(
          progress: progress.stream,
          outcome: outcome.future,
          cancel: () {},
        ),
      ));
      final step = (
        bounce: BounceRecord(
          render: const SelectedRender(sources: {0, 1, 4}),
          destination: 3,
          keepSources: true,
          plan: repository
              .measureBounce(const SelectedRender(sources: {0, 1, 4}))
              .plan,
        ),
        ready: true,
      );
      void press(PedalButton button) => control.activateFootBouncePedal(button);

      if (scene.endsWith('loop_colours')) {
        await appearance.choose(
          appearance.state.copyWith(
            footModeColours: FootModeColours.loopColours,
          ),
        );
      }
      control.setMode(InteractionMode.bounce);
      if (scene != 'sources_empty') {
        press(PedalButton.track1);
        press(PedalButton.track2);
        press(PedalButton.bank);
        press(PedalButton.track1);
        if (scene != 'sources_other_bank') press(PedalButton.bank);
      }
      if (scene == 'sources_length') control.setFootBounceLength(8);
      if (!scene.startsWith('sources')) {
        press(PedalButton.recPlay);
        switch (scene) {
          case 'destination' || 'destination_recording':
            break;
          case 'destination_replace' || 'destination_spanish':
            press(PedalButton.track3);
          default:
            press(PedalButton.track4);
        }
        if (scene == 'destination_replace') press(PedalButton.clear);
      }
      if (scene == 'bouncing' || done) {
        press(PedalButton.recPlay);
        progress.add(
          const RenderProgress(phase: RenderPhase.rendering, permille: 420),
        );
      }
      if (done) {
        when(() => repository.latestBounce(redo: false)).thenReturn(step);
        outcome.complete(const BounceOutcome(result: EngineResult.ok));
        await tester.pump();
        await tester.pump();
      }
      if (undone) {
        when(() => repository.undoBounce(channel: 3))
            .thenAnswer((_) async => EngineResult.ok);
        press(PedalButton.undo);
        when(() => repository.latestBounce(redo: false)).thenReturn(null);
        when(() => repository.latestBounce(redo: true)).thenReturn(step);
        await tester.pump();
        await tester.pump();
      }
      await pump(
        tester,
        locale: scene.endsWith('spanish') ? const Locale('es') : null,
      );
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_bounce_$scene.png'),
      );
      if (scene == 'bouncing') control.setMode(InteractionMode.record);
      unawaited(progress.close());
    }, skip: !rendersScreenshots);
  }

  testWidgets('the stage marks a loop playing at another speed', (
    tester,
  ) async {
    seed(
      const LooperState(
        status: EngineStatus(
          isConnected: true,
          devicePresent: true,
          deviceName: 'Segno',
          inputChannels: 2,
          outputChannels: 2,
        ),
        speed: SpeedFactor.twice,
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 96000),
          Track(channel: 1, state: TrackState.playing, lengthFrames: 96000),
          Track(channel: 2),
          Track(channel: 3),
        ],
      ),
    );
    await pump(tester);
    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(TracksView),
      matchesGoldenFile('goldens/tracks_speed_marker.png'),
    );
  }, skip: !rendersScreenshots);

  // The accepted Transpose frames (Penpot 11 Performance · Transpose): one
  // track, across banks, no selection, the pitch limit and the bypass; and,
  // undrawn there, a pitch on its way beside one the engine gave up on.
  // Then the stage's Transpose markers.
  LooperState transposed({
    Map<int, int> pitches = const {0: 2, 1: -3, 4: 7},
    Set<int> pending = const {},
    Set<int> refused = const {},
    bool bypassed = false,
    bool crowded = false,
    bool empty = false,
  }) => LooperState(
    transposeBypass: bypassed,
    transport: TransportState(
      looperMode: crowded ? LooperMode.band : LooperMode.multi,
      masterLengthFrames: 96000,
      loopBars: 2,
    ),
    status: const EngineStatus(
      isConnected: true,
      devicePresent: true,
      deviceName: 'Segno',
      inputChannels: 2,
      outputChannels: 2,
      sampleRate: 48000,
    ),
    tracks: [
      for (var channel = 0; channel < 8; channel++)
        if (empty || channel % 4 == 3)
          Track(channel: channel)
        else
          Track(
            channel: channel,
            state: crowded && channel != 0
                ? TrackState.stopped
                : TrackState.playing,
            muted: crowded && channel == 2,
            effects: [if (crowded) BuiltInEffect(type: TrackEffectType.delay)],
            lengthFrames: 96000,
            transpose: (
              stored: pitches[channel] ?? 0,
              effective:
                  bypassed ||
                      pending.contains(channel) ||
                      refused.contains(channel)
                  ? 0
                  : pitches[channel] ?? 0,
            ),
            transposeRefused: refused.contains(channel),
          ),
    ],
  );

  for (final locale in const [Locale('en'), Locale('es')]) {
    for (final scene in [
      'one',
      'banks',
      'none',
      'limit',
      'bypass',
      'wait',
      'empty',
    ]) {
      testWidgets('Foot Transpose $scene scene ($locale)', (tester) async {
        seed(
          transposed(
            pitches: scene == 'limit'
                ? const {0: 12, 1: -3}
                : const {0: 2, 1: -3, 4: 7},
            pending: scene == 'wait' ? const {0} : const {},
            refused: scene == 'wait' ? const {1} : const {},
            bypassed: scene == 'bypass',
            empty: scene == 'empty',
          ),
        );
        levels(
          MeterLevels(
            tracks: [
              for (final peak in [0.7, 0.45, 0.3, 0.0, 0.6, 0.35, 0.5])
                TrackLevels(peak: peak),
            ],
          ),
        );
        control.setMode(InteractionMode.transpose);
        if (scene == 'none') {
          control.activateFootTransposePedal(PedalButton.track1);
        }
        if (const {'banks', 'limit', 'wait'}.contains(scene)) {
          control.activateFootTransposePedal(PedalButton.track2);
        }
        if (scene == 'banks') {
          control
            ..activateFootTransposePedal(PedalButton.bank)
            ..activateFootTransposePedal(PedalButton.track1);
        }
        await pump(tester, locale: locale);
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byType(TracksView),
          matchesGoldenFile(
            'goldens/foot_transpose_${scene}_${locale.languageCode}.png',
          ),
        );
      }, skip: !rendersScreenshots);
    }

    // The Quantize foot mode (SEG-306), against its approved drawing.
    for (final scene in [
      'play',
      'prep',
      'take',
      'dub',
      'free',
      'song',
      'sync',
      'none',
    ]) {
      testWidgets('Foot Quantize $scene scene ($locale)', (tester) async {
        // Loops of one 4/4 bar, notes in sixteenths: played, then heard.
        const loops = <int, List<(double, double)>>{
          0: [
            (0, 0),
            (2.35, 2),
            (3.7, 4),
            (6.4, 5.45),
            (6.95, 6),
            (8.3, 8),
            (9.65, 10),
            (12.4, 12),
            (14.3, 14),
          ],
          1: [(3.6, 4), (8.35, 8), (10.4, 10), (15.55, 0)],
          2: [(0.1, 0.1), (3.25, 3.25), (7.8, 7.8), (12.2, 12.2)],
          3: [(0.3, 0.3), (4.45, 4.45), (7.6, 7.6), (12.4, 12.4)],
        };
        const eighths = LoopQuantize(LoopQuantizeNote.eighth);
        final noBeat = const {'free', 'song', 'sync'}.contains(scene);
        final state = LooperState(
          transport: TransportState(
            looperMode: switch (scene) {
              'free' => LooperMode.free,
              'song' => LooperMode.song,
              _ => LooperMode.multi,
            },
            syncTempo: scene != 'sync',
            tempoBpm: 84,
            tempoSource: TempoSource.manual,
            masterLengthFrames: 137143,
            loopBars: 1,
          ),
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            inputChannels: 2,
            outputChannels: 2,
            sampleRate: 48000,
          ),
          tracks: [
            for (var channel = 0; channel < 8; channel++)
              if (channel > 3)
                Track(channel: channel)
              else
                Track(
                  channel: channel,
                  state: scene == 'take' && channel == 0
                      ? TrackState.recording
                      : scene == 'dub' && channel == 0
                      ? TrackState.overdubbing
                      : TrackState.playing,
                  lengthFrames: 137143,
                  loopQuantizeOverride: switch (channel) {
                    0 when scene == 'prep' => const LoopQuantize(
                      LoopQuantizeNote.sixteenthTriplet,
                    ),
                    0 || 1 => eighths,
                    _ => LoopQuantize.off,
                  },
                  loopQuantizeState: channel > 1 || noBeat
                      ? LoopQuantizeState.asPlayed
                      : scene == 'prep' && channel == 0
                      ? LoopQuantizeState.preparing
                      : LoopQuantizeState.corrected,
                ),
          ],
        );
        seed(state);
        for (final MapEntry(key: channel, value: notes) in loops.entries) {
          when(() => repository.readLoopNotes(channel)).thenReturn([
            if (scene != 'take' || channel != 0)
              for (final (played, heard) in notes)
                LoopNote(
                  played: played / 16,
                  heard: (noBeat ? played : heard) / 16,
                ),
          ]);
        }
        control.setMode(InteractionMode.quantize);
        if (scene == 'none') {
          control.activateFootQuantizePedal(PedalButton.track1);
        }
        if (scene == 'prep') {
          control.activateFootQuantizePedal(PedalButton.track2);
        }
        await pump(tester, locale: locale);
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byType(TracksView),
          matchesGoldenFile(
            'goldens/foot_quantize_${scene}_${locale.languageCode}.png',
          ),
        );
      }, skip: !rendersScreenshots);
    }

    // Beside a full header (a section's next action, the mute square and FX),
    // and over Waves and Rings.
    for (final mode in [InteractionMode.record, InteractionMode.mute]) {
      testWidgets('the stage fits a Transpose in a full header, $mode '
          '($locale)', (tester) async {
        seed(
          transposed(
            pitches: const {0: 2, 1: -12, 2: 5},
            pending: const {1},
            crowded: true,
          ),
        );
        control.setMode(mode);
        await pump(tester, locale: locale);
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byType(TracksView),
          matchesGoldenFile(
            'goldens/tracks_transpose_full_${mode.name}_'
            '${locale.languageCode}.png',
          ),
        );
      }, skip: !rendersScreenshots);
    }

    for (final view in [TrackView.waves, TrackView.rings]) {
      testWidgets('the ${view.name} mark transposed tracks ($locale)', (
        tester,
      ) async {
        await appearance.choose(appearance.state.copyWith(trackView: view));
        seed(
          transposed(
            pitches: const {0: 2, 1: -12, 2: 5},
            pending: const {1},
            refused: const {2},
          ),
        );
        await pump(tester, locale: locale);
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byType(TracksView),
          matchesGoldenFile(
            'goldens/tracks_transpose_${view.name}_'
            '${locale.languageCode}.png',
          ),
        );
      }, skip: !rendersScreenshots);
    }

    for (final bypassed in [false, true]) {
      final name = bypassed ? 'bypassed' : 'heard';
      testWidgets('the stage marks transposed tracks, $name ($locale)', (
        tester,
      ) async {
        seed(
          transposed(
            pitches: const {0: 2, 1: -12, 2: 5},
            pending: const {1},
            refused: const {2},
            bypassed: bypassed,
          ),
        );
        await pump(tester, locale: locale);
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byType(TracksView),
          matchesGoldenFile(
            'goldens/tracks_transpose_${name}_${locale.languageCode}.png',
          ),
        );
      }, skip: !rendersScreenshots);
    }
  }

  // Another device's MIDI clock (#1228): what the band says of it, a Record
  // waiting for it, the locked tempo panel and what a loss says.
  for (final (scene, state, locale) in const [
    ('waiting', ClockState.waiting, 'en'),
    ('waiting', ClockState.waiting, 'es'),
    ('waiting_play', ClockState.synced, 'en'),
    ('synced', ClockState.synced, 'en'),
    ('panel', ClockState.synced, 'en'),
    ('panel', ClockState.synced, 'es'),
    ('lost', ClockState.lost, 'en'),
    ('lost_notice', ClockState.lost, 'en'),
    ('lost_notice', ClockState.lost, 'es'),
  ]) {
    testWidgets('a MIDI clock: $scene $locale', (tester) async {
      seed(
        LooperState(
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          transport: TransportState(
            tempoBpm: 124,
            tempoSource: TempoSource.external,
            clock: ClockStatus(state: state, bpm: 124),
          ),
          tracks: [
            if (scene.startsWith('waiting'))
              const Track(pending: true, pendingTrigger: ArmTrigger.clock)
            else
              const Track(state: TrackState.playing, lengthFrames: 96000),
            const Track(channel: 1),
            const Track(channel: 2),
            const Track(channel: 3),
          ],
        ),
      );
      await pump(tester, locale: Locale(locale));
      if (scene == 'panel') {
        await tester.tap(find.byKey(const Key('stage_band_bpm')));
      }
      if (scene == 'lost_notice') {
        notices.show(
          Notice(
            id: AppNoticeId.midiClockLost,
            tone: NoticeTone.warning,
            title: (l10n) => l10n.midiClockLostTitle,
            body: (l10n) => l10n.midiClockLostEnded,
          ),
        );
      }
      for (var frame = 0; frame < 60; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.takeException(), isNull);
      if (scene == 'lost_notice') {
        // The clock's readout made way, so what became of the take is said.
        final l10n = lookupAppLocalizations(Locale(locale));
        expect(
          find.textContaining(l10n.midiClockLostEnded, findRichText: true),
          findsOneWidget,
        );
      }
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile(
          'goldens/tracks_clock_$scene${locale == 'es' ? '_es' : ''}.png',
        ),
      );
      await tester.pump(const Duration(seconds: 12));
    }, skip: !rendersScreenshots);
  }

  // Foot Peel (the pen lists the mode, "Remove an overdub layer", but has no
  // screen of its own; it follows the Fade and Mixer layout): layer counts
  // with an overdubbing track, Bank B, an empty loop, and the Spanish
  // strings.
  for (final scene in ['default', 'bank', 'empty', 'spanish', 'peeled']) {
    testWidgets('Foot Peel $scene scene', (tester) async {
      Track track(
        int channel, {
        int layers = 0,
        TrackState state = TrackState.playing,
        int historySeq = 0,
      }) => Track(
        channel: channel,
        state: state,
        lengthFrames: 48000,
        peelDepth: layers,
        historySeq: historySeq,
      );
      seed(
        LooperState(
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            inputChannels: 2,
            outputChannels: 2,
          ),
          tracks: scene == 'empty'
              ? [
                  for (var channel = 0; channel < 8; channel++)
                    Track(channel: channel),
                ]
              : [
                  track(0, layers: 3),
                  track(1, historySeq: 7),
                  track(2, layers: 1, state: TrackState.overdubbing),
                  const Track(channel: 3),
                  track(4, layers: 2),
                  track(5),
                  track(6, layers: 1),
                  const Track(channel: 7),
                ],
        ),
      );
      control.setMode(InteractionMode.peel);
      if (scene == 'bank') control.browseBank(1);
      if (scene == 'peeled') {
        // Track 2's only overdub was just peeled: Undo brings it back.
        control.emit(
          control.state.copyWith(footPeeled: const [(channel: 1, seq: 7)]),
        );
      }
      await pump(
        tester,
        locale: scene == 'spanish' ? const Locale('es') : null,
      );
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_peel_$scene.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // The Sessions face (#1910): every saved session the player did not hide,
  // four to a page (#1921), with what opening one would end while a loop
  // plays. `page`: the second page, with two empty positions. `opening`: an
  // Open asked from the face and not settled. `failed`: one that did not
  // open. `hidden`: the open session is hidden, so the readout names it.
  // `stopped`: nothing playing. `none`: no saved session. A press shows a
  // session and a Hold opens it:
  // `preview` shows a session with recordings, `preview_setup` one that
  // holds a setup and no recordings, `preview_unreadable` one that does not
  // read, and `hold` a Hold to open halfway through.
  for (final scene in [
    'default',
    'page',
    'opening',
    'failed',
    'hidden',
    'stopped',
    'none',
    'spanish',
    'preview',
    'preview_setup',
    'preview_unreadable',
    'hold',
    'set',
    'set_song',
    'set_waiting',
    'set_es',
  ]) {
    testWidgets('Sessions face: $scene', (tester) async {
      seed(
        const LooperState(
          status: EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            inputChannels: 2,
            outputChannels: 2,
          ),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 2),
            Track(channel: 3),
          ],
        ),
      );
      if (scene == 'stopped') {
        seed(
          const LooperState(
            status: EngineStatus(
              isConnected: true,
              devicePresent: true,
              deviceName: 'Segno',
              inputChannels: 2,
              outputChannels: 2,
            ),
            tracks: [
              Track(state: TrackState.stopped, lengthFrames: 48000),
              Track(channel: 1),
            ],
          ),
        );
      }
      const sessions = [
        FootSessionEntry(
          id: 'a',
          name: 'Intro',
          trackCount: 2,
          tempoBpm: 84,
          looperMode: LooperMode.multi,
        ),
        FootSessionEntry(
          id: 'b',
          name: 'Evening loop',
          trackCount: 3,
          tempoBpm: 84,
          looperMode: LooperMode.song,
        ),
        FootSessionEntry(
          id: 'c',
          name: 'Slow one',
          trackCount: 2,
          tempoBpm: 72,
          looperMode: LooperMode.sync,
        ),
        FootSessionEntry(
          id: 'd',
          name: 'Stomp',
          trackCount: 4,
          tempoBpm: 120,
          looperMode: LooperMode.band,
        ),
        FootSessionEntry(
          id: 'e',
          name: 'Encore',
          trackCount: 3,
          tempoBpm: 96,
          looperMode: LooperMode.multi,
        ),
        // A prepared setup with nothing recorded.
        FootSessionEntry(
          id: 'f',
          name: 'Outro',
          tempoBpm: 96,
          looperMode: LooperMode.band,
        ),
      ];
      String chainOf(List<TrackEffectType> types) => encodeFxChain(
        FxChainEnvelope(
          entries: [for (final type in types) BuiltInEffect(type: type)],
        ),
      );
      SessionPreviewTrack recorded(int channel, int layers) =>
          SessionPreviewTrack(
            channel: channel,
            lengthFrames: 96000,
            baseLengthFrames: 96000,
            bars: 4,
            layers: layers,
            muted: false,
            fxCount: 0,
            liveLayerFile: 'track${channel}_lane0_L0.wav',
          );
      when(() => sessionRepository.readPreview(any())).thenAnswer((call) async {
        switch (call.positionalArguments.first as String) {
          case 'b':
            return SessionPreview(
              summary: SessionSummary(
                id: 'b',
                name: 'Evening loop',
                tempoBpm: 84,
                modifiedAt: DateTime(2020, 9, 7),
              ),
              tracks: [recorded(0, 2), recorded(1, 1), recorded(3, 4)],
              fxCount: 3,
              sampleRate: 48000,
              looperMode: LooperMode.song,
              loopBars: 4,
              inputChains: [
                chainOf(const [TrackEffectType.drive, TrackEffectType.delay]),
              ],
              allTracksChain: chainOf(const [TrackEffectType.compressor]),
            );
          case 'f':
            return SessionPreview(
              summary: SessionSummary(
                id: 'f',
                name: 'Outro',
                tempoBpm: 96,
                modifiedAt: DateTime(2020, 9, 7),
              ),
              tracks: const [],
              fxCount: 6,
              sampleRate: 48000,
              looperMode: LooperMode.band,
              loopBars: 8,
              inputChains: [
                chainOf(const [TrackEffectType.chorus, TrackEffectType.reverb]),
              ],
              trackChains: [
                chainOf(const [TrackEffectType.delay]),
              ],
              outputChains: [
                chainOf(const [TrackEffectType.eq, TrackEffectType.compressor]),
              ],
            );
          default:
            throw StateError('unreadable');
        }
      });
      // Name order: Encore, Evening loop, Intro, Outro, Slow one, Stomp.
      final catalogue = FootSessionCatalogue(
        sessions: switch (scene) {
          'none' => const [],
          'hidden' => [
            for (final session in sessions)
              if (session.id == 'a')
                FootSessionEntry(
                  id: session.id,
                  name: session.name,
                  onFace: false,
                  trackCount: session.trackCount,
                  tempoBpm: session.tempoBpm,
                  looperMode: session.looperMode,
                )
              else
                session,
          ],
          _ => sessions,
        },
        openId: scene == 'none' ? null : 'a',
        // A set being played (SEG-309): its songs, in its order.
        setlist: scene.startsWith('set')
            ? FootSetlist(
                name: 'Friday gig',
                songs: const ['f', 'a', 'd', 'b', 'c'],
                now: 'a',
                waiting: scene == 'set_waiting' ? 'd' : null,
                savedLoops: const {'d'},
              )
            : null,
      );
      control
        ..setSessionCatalogue(catalogue)
        ..setMode(InteractionMode.sessions);
      if (scene == 'failed') {
        // Encore is asked for and the session layer reports a failure.
        control
          ..activateFootSessionsPedal(PedalButton.track1, hold: true)
          ..setSessionCatalogue(
            FootSessionCatalogue(
              sessions: catalogue.sessions,
              openId: catalogue.openId,
              failureCount: 1,
            ),
          );
      }
      if (scene == 'page') {
        control.activateFootSessionsPedal(PedalButton.bank);
      }
      if (scene == 'opening') {
        control.activateFootSessionsPedal(PedalButton.track1, hold: true);
      }
      // A press: Evening loop, the setup-only Outro, and Encore, which the
      // repository cannot read.
      final tapped = switch (scene) {
        'preview' => PedalButton.track2,
        'preview_setup' => PedalButton.track4,
        'preview_unreadable' => PedalButton.track1,
        'set_song' => PedalButton.track4,
        _ => null,
      };
      if (tapped != null) control.activateFootSessionsPedal(tapped);
      await pump(
        tester,
        locale: scene == 'spanish' || scene == 'set_es'
            ? const Locale('es')
            : null,
      );
      // The shown session's manifest.
      await tester.pump();
      await tester.pump();
      const contact = Object();
      if (scene == 'hold') {
        control.footSessionsPressed(PedalButton.track2, contact);
        // The press shows the session at once; then its manifest lands.
        await tester.pump();
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_sessions_$scene.png'),
      );
      if (scene == 'hold') {
        control.footSessionsCancelled(PedalButton.track2, contact);
        await tester.pump();
      }
    }, skip: !rendersScreenshots);
  }

  // Foot Custom (pen 10 `uEukr`, and 20/03 `E7kQV` while a performance
  // records). The build dims only unassigned switches (`MV9wz`); the pen
  // also dims assigned Record / Play and Undo (write-back W2).
  for (final scene in ['default', 'recording']) {
    testWidgets('Foot Custom $scene scene', (tester) async {
      const selected = SelectedTrackScope();
      var setup = const PedalSetup()
          .withCustom(
            PedalButton.clear,
            bank: 0,
            pair: const ControlGesturePair(
              press: TrackOperationAction(
                operation: TrackOperation.mute,
                scope: selected,
              ),
            ),
          )
          .withCustom(
            PedalButton.recPlay,
            bank: 0,
            pair: const ControlGesturePair(
              hold: TrackOperationAction(
                operation: TrackOperation.peel,
                scope: selected,
              ),
            ),
          )
          .withCustom(
            PedalButton.undo,
            bank: 0,
            pair: const ControlGesturePair(
              hold: CommandAction(ControlCommand.redo),
            ),
          )
          .withCustom(
            PedalButton.track1,
            bank: 0,
            pair: const ControlGesturePair(
              press: UnavailableAction('instrument:transpose'),
              hold: TrackOperationAction(
                operation: TrackOperation.reverse,
                scope: selected,
              ),
            ),
          )
          .withCustom(
            PedalButton.track2,
            bank: 0,
            pair: const ControlGesturePair(
              press: ModeAction(InteractionMode.fx),
              hold: UnavailableAction('tuner'),
            ),
          )
          .withCustom(
            PedalButton.track3,
            bank: 0,
            pair: const ControlGesturePair(
              press: TrackOperationAction(
                operation: TrackOperation.fade,
                scope: selected,
              ),
              hold: TrackOperationAction(
                operation: TrackOperation.peel,
                scope: selected,
              ),
            ),
          )
          .withCustom(
            PedalButton.track4,
            bank: 0,
            pair: const ControlGesturePair(
              press: ModeAction(InteractionMode.mixer),
              hold: UnavailableAction('instrument:speed'),
            ),
          );
      if (scene == 'recording') {
        setup = setup.withCustom(
          PedalButton.stop,
          bank: 0,
          pair: const ControlGesturePair(
            press: CommandAction(ControlCommand.recordPerformance),
          ),
        );
        when(() => performanceRecorder.state).thenReturn(
          const PerformanceRecorderArmed(
            elapsed: Duration(minutes: 1, seconds: 23),
            overrun: false,
          ),
        );
      }
      seed(
        LooperState(
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            inputChannels: 2,
            outputChannels: 2,
          ),
          tracks: [
            for (var channel = 0; channel < 8; channel++)
              Track(
                channel: channel,
                state: channel < 3 ? TrackState.playing : TrackState.empty,
                lengthFrames: channel < 3 ? 48000 : 0,
              ),
          ],
        ),
      );
      await tester.runAsync(() => control.setPedalSetup(setup));
      control.setMode(InteractionMode.custom);
      if (scene == 'recording') {
        performance.status.add(PerformanceCaptureStatus.armed);
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      await pump(tester);
      expect(tester.takeException(), isNull);
      if (scene == 'recording') {
        expect(control.state.customLit[PedalButton.stop], isTrue);
      }
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile(
          scene == 'default'
              ? 'goldens/foot_custom.png'
              : 'goldens/foot_custom_recording.png',
        ),
      );
    }, skip: !rendersScreenshots);
  }

  // Foot Custom with the map a console starts with (#1908): both banks, and
  // bank A in Spanish.
  // The Fade all scenes put it on a press and on a hold (SEG-155).
  for (final scene in [
    'bank_a',
    'bank_b',
    'spanish',
    'fade_all',
    'fade_all_spanish',
    'fade_all_large',
  ]) {
    testWidgets('Foot Custom default map, $scene', (tester) async {
      seed(
        LooperState(
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            inputChannels: 2,
            outputChannels: 2,
          ),
          tracks: [
            for (var channel = 0; channel < 8; channel++)
              Track(
                channel: channel,
                state: channel < 3 ? TrackState.playing : TrackState.empty,
                lengthFrames: channel < 3 ? 48000 : 0,
              ),
          ],
        ),
      );
      const fadeAll = TrackOperationAction(
        operation: TrackOperation.fade,
        scope: AllTracksScope(),
      );
      final setup = scene.startsWith('fade_all')
          ? PedalSetup.fresh
                .withCustom(
                  PedalButton.undo,
                  bank: 0,
                  pair: const ControlGesturePair(press: fadeAll, hold: fadeAll),
                )
                .withCustom(
                  PedalButton.track1,
                  bank: 0,
                  pair: const ControlGesturePair(press: fadeAll, hold: fadeAll),
                )
          : PedalSetup.fresh;
      await tester.runAsync(() => control.setPedalSetup(setup));
      control.setMode(InteractionMode.custom);
      if (scene == 'bank_b') control.toggleBank();
      await pump(
        tester,
        locale: scene.endsWith('spanish') ? const Locale('es') : null,
        largeText: scene.endsWith('large'),
      );
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_custom_default_$scene.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // The foot Tuner (pen 23/1 `o9d3X`, 23/2 `lDOKf`, 23/3 `d9CLS`, 23/4
  // `sMhKO`, 23/5 `ta3Fj`; #1229) and the Spanish probe.
  for (final scene in [
    'tune',
    'in_tune',
    'no_signal',
    'monitoring',
    '18_inputs',
    'spanish',
    'sharp',
  ]) {
    testWidgets('Foot Tuner $scene scene', (tester) async {
      when(() => repository.setTunerInput(input: any(named: 'input')))
          .thenReturn(EngineResult.ok);
      when(() => repository.setTunerMute(any())).thenReturn(EngineResult.ok);
      final wide = scene == '18_inputs';
      seed(
        LooperState(
          status: EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            inputChannels: wide ? 18 : 4,
            outputChannels: 2,
          ),
          tracks: [
            for (var channel = 0; channel < 8; channel++)
              Track(channel: channel),
          ],
        ),
      );
      inputNames = wide
          ? const {
              16: 'Ambient microphone left',
              17: 'Ambient microphone right',
            }
          : const {
              0: 'Acoustic guitar',
              1: 'Lead vocal microphone',
              2: 'Keyboard left',
              3: 'Keyboard right',
            };
      // E2 is 82.41 Hz; 18 cents flat is the pen's −18.0.
      const flat = 81.5539;
      const inTune = 82.4069;
      // F sharp 2, 5 cents sharp: the note name carries U+266F (#1730).
      const sharp = 92.7660;
      final hz = switch (scene) {
        'in_tune' => inTune,
        'sharp' => sharp,
        'no_signal' || '18_inputs' => 0.0,
        _ => flat,
      };
      tunerReading = TunerState(
        input: wide ? 16 : 0,
        hz: hz,
        pitch: hz > 0 ? pitchFromHz(hz) : null,
      );
      control.setMode(InteractionMode.tuner);
      if (scene == 'monitoring') {
        control.activateFootTunerPedal(PedalButton.stop);
      }
      if (wide) {
        for (var page = 0; page < 4; page++) {
          control.activateFootTunerPedal(PedalButton.bank);
        }
      }
      await pump(
        tester,
        locale: scene == 'spanish' ? const Locale('es') : null,
      );
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_tuner_$scene.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // The accepted FX face (segno-ui.pen 10/03 `noDGu`) and the approved FX
  // held-contact proposal (`ri60q`): four bound track switches, two Toggle
  // and two Hold, the held one lit while its contact is down (#1229).
  // `pedal`: switch 1 drives one pedal of a factory rack by its slot, the
  // Lo-Fi Rack's Distortion built on the Overdrive, so the face names the
  // pedal (#1750).
  // SEG-240, board FootFxStates: a chain on, one with effects off, an empty
  // one and one off; then more effects than fit, and in Spanish.
  for (final scene in ['states', 'states_es', 'states_held', 'states_long']) {
    testWidgets('Foot FX $scene', (tester) async {
      const names = ['GUITAR', 'BOOM', 'RC20', 'VOX'];
      for (final (channel, name) in names.indexed) {
        await tracks.rename(channel, name);
      }
      BuiltInEffect fx(TrackEffectType type, {bool on = true}) =>
          BuiltInEffect(type: type, slotId: type.name, enabled: on);
      final boom = [
        fx(TrackEffectType.delay),
        fx(TrackEffectType.reverb),
        fx(TrackEffectType.filter, on: false),
        fx(TrackEffectType.tremolo, on: false),
        if (scene == 'states_long') ...[
          fx(TrackEffectType.drive),
          fx(TrackEffectType.octaver),
        ],
      ];
      when(repository.allTrackChains).thenReturn(const {1: FxChainEnvelope()});
      when(() => repository.trackEffects(1)).thenReturn(boom);
      when(() => repository.trackChainEnabled(1)).thenReturn(true);
      when(() => repository.fxChainHeld(any())).thenReturn(false);
      const main = FxChainTarget(FxAddress(stage: FxStage.output));
      if (scene == 'states_long') {
        when(() => repository.outputEffects(0)).thenReturn([boom.first]);
        when(() => repository.outputChainEnabled(0)).thenReturn(true);
      }
      seed(
        LooperState(
          outputBusCount: 1,
          // Track 1's own switch is on, but its chain does not fit.
          fxHeld: {
            if (scene == 'states_held') const FxAddress(stage: FxStage.track),
          },
          outputChains: {
            if (scene == 'states_long')
              0: FxChainEnvelope(entries: [boom.first]),
          },
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          tracks: [
            Track(
              state: TrackState.playing,
              lengthFrames: 96000,
              effects: [fx(TrackEffectType.drive), fx(TrackEffectType.delay)],
            ),
            Track(
              channel: 1,
              state: TrackState.playing,
              lengthFrames: 96000,
              effects: boom,
            ),
            const Track(
              channel: 2,
              state: TrackState.playing,
              lengthFrames: 96000,
            ),
            Track(
              channel: 3,
              state: TrackState.playing,
              lengthFrames: 96000,
              chainEnabled: false,
              effects: [fx(TrackEffectType.echo), fx(TrackEffectType.reverb)],
            ),
          ],
        ),
      );
      await tester.runAsync(
        () => control.setGlobalBindings(
          PedalBindingSet([
            PedalBinding(
              key: const PedalBindingKey(button: PedalButton.track2, bank: 0),
              target: const FxSlotTarget(
                address: FxAddress(stage: FxStage.track, index: 1),
                slotId: 'filter',
              ).canonicalString(),
            ),
            // A pedal with a hold, and Clear bound to the output.
            if (scene == 'states_long') ...[
              PedalBinding(
                key: const PedalBindingKey(button: PedalButton.track4, bank: 0),
                target: main.canonicalString(),
                holdTarget: const FxSlotTarget(
                  address: FxAddress(stage: FxStage.track, index: 1),
                  slotId: 'delay',
                ).canonicalString(),
              ),
              PedalBinding(
                key: const PedalBindingKey(button: PedalButton.clear),
                target: main.canonicalString(),
              ),
            ],
          ]),
        ),
      );
      control.setMode(InteractionMode.fx);
      await pump(
        tester,
        locale: scene == 'states_es' ? const Locale('es') : null,
      );
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_fx_$scene.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // SEG-298: FX mode's Inputs, reached with a Bank hold. Input 1's effects are
  // on and input 2's off, input 3 has none, and the fourth pedal is assigned
  // to the main output.
  for (final scene in ['inputs', 'inputs_es', 'inputs_large', 'inputs_page']) {
    testWidgets('Foot FX $scene', (tester) async {
      final spanish = scene == 'inputs_es';
      inputNames = {0: spanish ? 'Guitarra' : 'Guitar', 1: 'Voz', 4: 'Synth'};
      BuiltInEffect fx(TrackEffectType type) =>
          BuiltInEffect(type: type, slotId: type.name);
      final effects = {
        0: [fx(TrackEffectType.drive), fx(TrackEffectType.delay)],
        1: [fx(TrackEffectType.reverb), fx(TrackEffectType.filter)],
        4: [fx(TrackEffectType.echo)],
      };
      final output = [
        BuiltInEffect(
          type: TrackEffectType.compressor,
          slotId: 'compressor',
          module: 'Compressor',
        ),
      ];
      when(repository.allMonitors).thenReturn({
        for (final MapEntry(key: input, value: chain) in effects.entries)
          input: InputMonitor(
            input: input,
            effects: chain,
            chainEnabled: input != 1,
          ),
      });
      when(() => repository.fxChainHeld(any())).thenReturn(false);
      for (var input = 0; input < 6; input++) {
        when(() => repository.monitorEffects(input))
            .thenReturn(effects[input] ?? const []);
        when(() => repository.monitorChainEnabled(input))
            .thenReturn(input != 1);
      }
      when(() => repository.outputEffects(0)).thenReturn(output);
      when(() => repository.outputChainEnabled(0)).thenReturn(true);
      seed(
        LooperState(
          outputBusCount: 1,
          outputChains: {0: FxChainEnvelope(entries: output)},
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 6,
            outputChannels: 2,
          ),
          tracks: [
            for (var channel = 0; channel < 8; channel++)
              Track(channel: channel),
          ],
        ),
      );
      await tester.runAsync(
        () => control.setGlobalBindings(
          PedalBindingSet([
            PedalBinding(
              key: const PedalBindingKey(button: PedalButton.track4, bank: 0),
              target: const FxChainTarget(FxAddress(stage: FxStage.output))
                  .canonicalString(),
            ),
          ]),
        ),
      );
      control
        ..setMode(InteractionMode.fx)
        ..switchFootFxDomain();
      if (scene == 'inputs_page') control.nextFootFxPage();
      await pump(
        tester,
        locale: spanish ? const Locale('es') : null,
        largeText: scene == 'inputs_large',
      );
      tester
          .element(find.byType(TracksView))
          .read<MonitorCubit>()
          .projectFromRepository();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_fx_$scene.png'),
      );
    }, skip: !rendersScreenshots);
  }

  for (final scene in ['default', 'held', 'spanish', 'pedal', 'pedal-es']) {
    testWidgets('Foot FX $scene accepted scene', (tester) async {
      // Every pedal is bound to an input's chain, or to one effect in it.
      List<TrackEffect> rack(
        String id,
        String name,
        List<TrackEffectType> types,
      ) => [
        for (final type in types)
          BuiltInEffect(
            type: type,
            rack: FxRack(id: id, name: name),
          ),
      ];
      final effects = [
        if (scene.startsWith('pedal'))
          [
            BuiltInEffect(
              type: TrackEffectType.overdrive,
              slotId: 'lofi-distort',
              module: 'Distortion',
              rack: const FxRack(id: 'r0', name: 'Grubby', art: 'lo-fi'),
            ),
            ...rack('r1', 'Room', [TrackEffectType.reverb]),
          ]
        else
          [
            ...rack('r0', 'Clean Boost', [TrackEffectType.drive]),
            ...rack('r1', 'Room', [TrackEffectType.reverb]),
          ],
        rack('r2', 'Light FX 1', [TrackEffectType.delay]),
        rack('r3', 'Funk Wah', [TrackEffectType.filter, TrackEffectType.drive]),
        rack('r4', 'Ballad', [TrackEffectType.reverb, TrackEffectType.delay]),
      ];
      when(repository.allMonitors).thenReturn({
        for (var input = 0; input < 4; input++)
          input: InputMonitor(
            input: input,
            effects: effects[input],
            // Input 1 and 4 are on; a momentary one only while held.
            chainEnabled:
                input == 0 || input == 3 || (input == 1 && scene == 'held'),
          ),
      });
      // A target's reading also asks whether a hold has the chain.
      when(() => repository.fxChainHeld(any())).thenReturn(false);
      for (var input = 0; input < 4; input++) {
        when(() => repository.monitorEffects(input)).thenReturn(effects[input]);
        // Input 1 and 4 are on; the momentary ones rest off.
        when(() => repository.monitorChainEnabled(input))
            .thenReturn(input == 0 || input == 3);
      }
      when(
        () => repository.setMonitorChainEnabled(
          input: any(named: 'input'),
          enabled: any(named: 'enabled'),
        ),
      ).thenReturn(EngineResult.ok);
      seed(
        LooperState(
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            inputChannels: 4,
            outputChannels: 2,
          ),
          tracks: [
            for (var channel = 0; channel < 8; channel++)
              Track(channel: channel),
          ],
        ),
      );
      PedalBinding bind(
        PedalButton button,
        int input, {
        BindingBehavior behavior = BindingBehavior.toggle,
      }) => PedalBinding(
        key: PedalBindingKey(button: button, bank: 0),
        target:
            (scene.startsWith('pedal') && input == 0
                    ? FxSlotTarget(
                        address: FxAddress(stage: FxStage.input, index: input),
                        slotId: 'lofi-distort',
                      )
                    : FxChainTarget(
                        FxAddress(stage: FxStage.input, index: input),
                      ))
                .canonicalString(),
        behavior: behavior,
      );
      await tester.runAsync(
        () => control.setGlobalBindings(
          PedalBindingSet([
            bind(PedalButton.track1, 0),
            bind(PedalButton.track2, 1, behavior: BindingBehavior.momentary),
            bind(PedalButton.track3, 2, behavior: BindingBehavior.momentary),
            bind(PedalButton.track4, 3),
          ]),
        ),
      );
      control.setMode(InteractionMode.fx);
      await pump(
        tester,
        locale: scene == 'spanish' || scene == 'pedal-es'
            ? const Locale('es')
            : null,
      );
      tester
          .element(find.byType(TracksView))
          .read<MonitorCubit>()
          .projectFromRepository();
      await tester.pump();
      final contact = Object();
      if (scene == 'held') {
        when(
          () => repository.settleFxRecipes(
            waitForCallback: any(named: 'waitForCallback'),
            cancelled: any(named: 'cancelled'),
          ),
        ).thenAnswer((_) async => EngineResult.ok);
        when(() => repository.monitorChainEnabled(1)).thenReturn(true);
        control.footFxPressed(PedalButton.track2, contact);
        await tester.pump();
        await tester.pump();
        // The state's words have swapped.
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_fx_$scene.png'),
      );
      if (scene == 'held') {
        control.footFxReleased(PedalButton.track2, contact);
        await tester.pump();
      }
    }, skip: !rendersScreenshots);
  }

  // Multiply and Divide (#1168), pen section 16: Multiply 01, Divide 03,
  // Divide on Bank B (06), an empty bank (07), and the Spanish strings.
  for (final (scene, mode) in [
    ('multiply', InteractionMode.multiply),
    ('divide', InteractionMode.divide),
    ('divide_beats', InteractionMode.divide),
    ('divide_bank', InteractionMode.divide),
    ('divide_empty', InteractionMode.divide),
    ('divide_overdub', InteractionMode.divide),
    ('spanish', InteractionMode.divide),
    ('large', InteractionMode.divide),
  ]) {
    testWidgets('Foot Multiply / Divide $scene scene (pen 16)', (tester) async {
      Track track(
        int channel, {
        int length = 48000,
        int multiple = 1,
        int syncDivisor = 0,
        int undoDepth = 0,
        TrackState state = TrackState.playing,
      }) => Track(
        channel: channel,
        state: state,
        lengthFrames: length,
        multiple: multiple,
        syncDivisor: syncDivisor,
        undoDepth: undoDepth,
      );
      seed(
        LooperState(
          // Two bars, or 7 beats: a loop whose last bar is short.
          transport: TransportState(
            deviceRunning: true,
            masterLengthFrames: 48000,
            loopBars: scene == 'divide_beats' ? 0 : 2,
            loopBeats: scene == 'divide_beats' ? 7 : 8,
          ),
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          tracks: scene == 'divide_empty'
              ? [
                  for (var channel = 0; channel < 8; channel++)
                    Track(channel: channel),
                ]
              : [
                  track(0),
                  track(
                    1,
                    length: 96000,
                    multiple: 2,
                    undoDepth: 1,
                    state: scene == 'divide_overdub'
                        ? TrackState.overdubbing
                        : TrackState.playing,
                  ),
                  track(2, length: 24000, syncDivisor: 2),
                  const Track(channel: 3),
                  track(4, length: 192000, multiple: 4),
                  track(5, length: 12000, syncDivisor: 4),
                  track(6, length: 30000),
                  const Track(channel: 7),
                ],
        ),
      );
      control
        ..selectTrack(scene == 'divide_bank' ? 4 : 1)
        ..setMode(mode);
      await pump(
        tester,
        locale: scene == 'spanish' ? const Locale('es') : null,
        largeText: scene == 'large',
      );
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_length_$scene.png'),
      );
    }, skip: !rendersScreenshots);
  }

  for (final large in const [false, true]) {
    testWidgets('console main window (16" panel decal)'
        '${large ? ', large text' : ''}', (tester) async {
      // The real per-track names shown on the console.
      const names = ['GUITAR', 'BOOM', 'RC20', 'VOX'];
      for (var i = 0; i < names.length; i++) {
        await tracks.rename(i, names[i]);
      }
      levels(
        const MeterLevels(
          tracks: [
            TrackLevels(peak: 0.9),
            TrackLevels(peak: 0.68),
            TrackLevels(peak: 0.55),
          ],
        ),
      );
      seed(
        const LooperState(
          status: EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 96000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 96000),
            // RC20: loaded (has content) but muted.
            Track(
              channel: 2,
              state: TrackState.playing,
              muted: true,
              lengthFrames: 96000,
            ),
            Track(channel: 3),
          ],
        ),
      );
      await pump(tester, largeText: large);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile(
          'goldens/tracks_main_window${large ? '_large' : ''}.png',
        ),
      );
    }, skip: !rendersScreenshots);
  }

  // SEG-229: the header chips (option B) in Mute mode and a stopped well
  // (option 1), in English and Spanish.
  for (final locale in const ['en', 'es']) {
    testWidgets('Mute mode chips and a stopped well ($locale)', (tester) async {
      const names = ['GUITAR', 'BOOM', 'RC20', 'VOX'];
      for (var i = 0; i < names.length; i++) {
        await tracks.rename(i, names[i]);
      }
      levels(
        const MeterLevels(
          tracks: [TrackLevels(peak: 0.9), TrackLevels(peak: 0.68)],
        ),
      );
      seed(
        const LooperState(
          status: EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 96000),
            Track(
              channel: 1,
              state: TrackState.playing,
              muted: true,
              lengthFrames: 96000,
            ),
            Track(channel: 2, state: TrackState.stopped, lengthFrames: 96000),
            Track(channel: 3),
          ],
        ),
      );
      control.setMode(InteractionMode.mute);
      await pump(tester, locale: Locale(locale));
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/tracks_mute_stopped_$locale.png'),
      );
    }, skip: !rendersScreenshots);

    // SEG-201: tracks that wait to start and to stop beside the primary.
    for (final view in TrackView.values) {
      testWidgets('tracks waiting to start and stop, ${view.name} '
          '($locale)', (tester) async {
        const names = ['GUITAR', 'VERSE', 'CHORUS', 'VOX'];
        for (var i = 0; i < names.length; i++) {
          await tracks.rename(i, names[i]);
        }
        await appearance.choose(appearance.state.copyWith(trackView: view));
        when(() => repository.playhead)
            .thenReturn(const Playhead(loop: 0.7, tracks: [0.7, 0, 0.35, 0.7]));
        when(() => repository.beatsToPassEnd(2)).thenReturn(11);
        const loop = 96000 * 4;
        seed(
          const LooperState(
            status: EngineStatus(
              isConnected: true,
              devicePresent: true,
              deviceName: 'Segno',
              sampleRate: 48000,
              inputChannels: 2,
              outputChannels: 2,
            ),
            transport: TransportState(
              deviceRunning: true,
              tempoBpm: 120,
              tempoSource: TempoSource.manual,
              masterLengthFrames: loop,
              loopBars: 4,
              loopBeats: 16,
              primaryTrack: 0,
              looperMode: LooperMode.sync,
            ),
            tracks: [
              Track(state: TrackState.playing, lengthFrames: loop),
              Track(
                channel: 1,
                state: TrackState.stopped,
                lengthFrames: loop,
                wait: TrackWait.start,
                waitProgress: 0.6,
              ),
              Track(
                channel: 2,
                state: TrackState.playing,
                lengthFrames: loop * 2,
                multiple: 2,
                wait: TrackWait.end,
              ),
              Track(
                channel: 3,
                state: TrackState.playing,
                lengthFrames: loop,
                wait: TrackWait.fade,
              ),
            ],
          ),
        );
        await pump(tester, locale: Locale(locale));
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byType(TracksView),
          matchesGoldenFile('goldens/tracks_waiting_${view.name}_$locale.png'),
        );
      }, skip: !rendersScreenshots);
    }

    // SEG-241: the whole loop stopped in Mute.
    testWidgets('Mute with the loop stopped ($locale)', (tester) async {
      const names = ['GUITAR', 'BOOM', 'RC20', 'VOX'];
      for (var i = 0; i < names.length; i++) {
        await tracks.rename(i, names[i]);
      }
      seed(
        const LooperState(
          status: EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          tracks: [
            Track(state: TrackState.stopped, lengthFrames: 96000),
            Track(
              channel: 1,
              state: TrackState.stopped,
              muted: true,
              lengthFrames: 96000,
            ),
            Track(channel: 2, state: TrackState.stopped, lengthFrames: 96000),
            Track(channel: 3),
          ],
        ),
      );
      control.setMode(InteractionMode.mute);
      await pump(tester, locale: Locale(locale));
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/tracks_mute_parked_$locale.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // SEG-143: a track that plays in reverse wears REV in every track view; the
  // Mute scene has the fullest header, in Spanish.
  for (final (scene, view) in const [
    ('meters', TrackView.meters),
    ('waves', TrackView.waves),
    ('rings', TrackView.rings),
    ('mute_es', TrackView.meters),
  ]) {
    testWidgets('a reversed track: $scene', (tester) async {
      const names = ['GUITAR', 'BOOM', 'RC20', 'VOX'];
      for (var i = 0; i < names.length; i++) {
        await tracks.rename(i, names[i]);
      }
      await appearance.choose(appearance.state.copyWith(trackView: view));
      levels(
        const MeterLevels(
          tracks: [
            TrackLevels(peak: 0.95),
            TrackLevels(peak: 0.5),
            TrackLevels(peak: 0.6),
          ],
        ),
      );
      final effects = [BuiltInEffect(type: TrackEffectType.drive)];
      seed(
        LooperState(
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          transport: const TransportState(
            tempoBpm: 120,
            tempoSource: TempoSource.manual,
          ),
          tracks: [
            const Track(
              state: TrackState.playing,
              lengthFrames: 192000,
              reversed: true,
            ),
            Track(
              channel: 1,
              state: TrackState.playing,
              lengthFrames: 192000,
              reversed: true,
              effects: effects,
            ),
            Track(
              channel: 2,
              state: TrackState.playing,
              lengthFrames: 192000,
              muted: true,
              reversed: true,
              effects: effects,
            ),
            const Track(channel: 3),
          ],
        ),
      );
      if (scene == 'mute_es') control.setMode(InteractionMode.mute);
      await pump(
        tester,
        locale: scene == 'mute_es' ? const Locale('es') : null,
      );
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/tracks_reverse_$scene.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // SEG-229: a Song names each section pedal's next action in a word chip.
  for (final locale in const ['en', 'es']) {
    testWidgets('Song sections name the pedal action ($locale)', (
      tester,
    ) async {
      const names = ['INTRO', 'VERSE', 'CHORUS', 'OUTRO'];
      for (var i = 0; i < names.length; i++) {
        await tracks.rename(i, names[i]);
      }
      levels(const MeterLevels(tracks: [TrackLevels(peak: 0.8)]));
      seed(
        const LooperState(
          status: EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          transport: TransportState(looperMode: LooperMode.song),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 96000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 96000),
            Track(channel: 2),
            Track(channel: 3),
          ],
        ),
      );
      await pump(tester, locale: Locale(locale));
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/tracks_song_verbs_$locale.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // SEG-193: the session name as the button of its menu.
  for (final locale in const [Locale('en'), Locale('es')]) {
    final tag = locale.languageCode == 'es' ? '_es' : '';
    for (final (scene, name, edited, open, message, look) in const [
      ('unsaved', null, false, false, false, null),
      ('saved', 'Evening loop', false, false, false, null),
      ('edited', 'Evening loop', true, false, false, null),
      ('edited_message', 'Evening loop', true, false, true, null),
      ('menu', 'Evening loop', true, true, false, null),
      ('menu_message', 'Evening loop', true, true, true, null),
      ('menu_large', 'Evening loop', true, true, false, 'large'),
      ('menu_contrast', 'Evening loop', true, true, false, 'contrast'),
      ('menu_foot_mode', 'Evening loop', true, true, false, 'mute'),
      ('long', _longSession, true, false, false, null),
      ('long_message', _longSession, true, false, true, null),
      ('long_menu', _longSession, true, true, false, null),
    ]) {
      testWidgets('the session name: $scene$tag', (tester) async {
        seed(
          const LooperState(
            status: EngineStatus(
              isConnected: true,
              devicePresent: true,
              deviceName: 'Segno',
              sampleRate: 48000,
              inputChannels: 2,
              outputChannels: 2,
            ),
            transport: TransportState(
              tempoBpm: 84,
              tempoSource: TempoSource.manual,
            ),
            tracks: [
              Track(state: TrackState.playing, lengthFrames: 96000),
              Track(channel: 1),
              Track(channel: 2),
              Track(channel: 3),
            ],
          ),
        );
        when(() => session.state).thenReturn(
          name == null
              ? const SessionState()
              : SessionState(
                  currentSessionId: 's-1',
                  currentSessionName: name,
                  sessions: [SessionSummary(id: 's-1', name: name)],
                  edited: edited,
                ),
        );
        if (look == 'mute') control.setMode(InteractionMode.mute);
        await pump(
          tester,
          locale: locale,
          largeText: look == 'large',
          highContrast: look == 'contrast',
        );
        if (message) {
          notices.show(
            Notice(
              id: 'said',
              tone: NoticeTone.warning,
              title: (l10n) => l10n.librarySaveFailed,
            ),
          );
          for (var frame = 0; frame < 60; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
        }
        if (open) {
          await tester.tap(find.byKey(const Key('stage_session_name')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          expect(find.byKey(const Key('stage_session_menu')), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/tracks_session_name_$scene$tag.png'),
        );
        notices.clear('said');
        await tester.pump(const Duration(milliseconds: 400));
      }, skip: !rendersScreenshots);
    }
  }

  // SEG-193: the name beside every readout at once, in the narrowest band.
  for (final locale in const [Locale('en'), Locale('es')]) {
    for (final warned in [false, true]) {
      final tag = '${warned ? '_warned' : ''}_${locale.languageCode}';
      testWidgets('the session name in a crowded band$tag', (tester) async {
        seed(
          const LooperState(
            status: EngineStatus(
              isConnected: true,
              devicePresent: true,
              deviceName: 'Segno',
              sampleRate: 48000,
              inputChannels: 2,
              outputChannels: 2,
            ),
            transport: TransportState(
              tempoBpm: 124,
              tempoSource: TempoSource.external,
              clock: ClockStatus(state: ClockState.synced, bpm: 124),
              countingIn: true,
              countInBeatsLeft: 4,
            ),
            tracks: [Track(), Track(channel: 1)],
          ),
        );
        backing = stageBacking(
          const BackingCubitState(
            backing: BackingState(
              loaded: BackingItem(digest: 'a', name: 'Groove in A'),
              player: BackingPlayerState(
                transport: BackingTransport.playing,
                position: 72 * 48000,
                frames: 220 * 48000,
                sampleRate: 48000,
              ),
            ),
          ),
        );
        when(() => performanceRecorder.state).thenReturn(
          PerformanceRecorderArmed(
            elapsed: const Duration(minutes: 3, seconds: 42),
            overrun: warned,
            lowDiskWarning: warned,
          ),
        );
        when(() => session.state).thenReturn(
          const SessionState(
            currentSessionId: 's-1',
            currentSessionName: 'Evening loop',
            sessions: [SessionSummary(id: 's-1', name: 'Evening loop')],
            edited: true,
          ),
        );
        await pump(tester, locale: locale);
        tester.view.physicalSize = const Size(1200, 800);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/tracks_session_name_crowded$tag.png'),
        );
      }, skip: !rendersScreenshots);
    }
  }

  // SEG-194: the tempo panel above the footer (STAGE / Tempo panel), with
  // the footer naming the count-in and the click beside the tempo.
  for (final scene in const [
    'open',
    'locked',
    'first',
    'sound',
    'spanish',
    'unset',
    'refused',
    'refused_es',
    'too_slow',
    'too_slow_es',
    'tap_too_slow',
  ]) {
    testWidgets('the tempo panel: $scene', (tester) async {
      seed(
        LooperState(
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 4,
          ),
          outputBusCount: 2,
          transport: scene == 'unset'
              ? const TransportState()
              : TransportState(
                  // The widest a tempo gets, as it is changed.
                  tempoBpm: scene == 'spanish' ? 128.47 : 84,
                  tempoSource: TempoSource.manual,
                ),
          // Locked: a take recorded off the bar grid used the tempo. First:
          // the loop is from before any tempo was set (SEG-278).
          tempoFollow: scene == 'locked'
              ? TempoFollowState.noGrid
              : scene.contains('too_slow')
              ? TempoFollowState.retimes
              : TempoFollowState.free,
          tracks: [
            if (scene == 'locked' ||
                scene == 'first' ||
                scene.contains('too_slow'))
              const Track(state: TrackState.playing, lengthFrames: 96000)
            else
              const Track(),
            const Track(channel: 1),
            const Track(channel: 2),
            const Track(channel: 3),
          ],
        ),
      );
      if (scene == 'sound') {
        tempoState = const TempoState(
          soundStart: true,
          recordStartReady: true,
          clickMode: ClickMode.playRec,
          clickModeReady: true,
        );
      }
      if (scene == 'spanish') {
        // The longest pair the footer names.
        tempoState = const TempoState(
          countInBars: 4,
          recordStartReady: true,
          clickMode: ClickMode.playRec,
          clickModeReady: true,
        );
      }
      await pump(
        tester,
        locale: scene == 'spanish' || scene.endsWith('_es')
            ? const Locale('es')
            : null,
      );
      await tester.tap(find.byKey(const Key('stage_band_bpm')));
      await tester.pump();
      // The panel's 160 ms opening motion.
      await tester.pump(const Duration(milliseconds: 200));
      if (scene.startsWith('refused')) {
        await tester.tap(find.byKey(const Key('stage_tempo_clear')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }
      if (scene.startsWith('too_slow')) {
        await tester.tap(find.byKey(const Key('stage_tempo_half')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }
      if (scene == 'tap_too_slow') {
        // The app raises it: a tapped tempo is refused after the tap.
        notices.show(
          Notice(
            id: AppNoticeId.tempoRefused,
            tone: NoticeTone.warning,
            title: tempoRefusalReason(EngineResult.capacity),
          ),
        );
        for (var frame = 0; frame < 30; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      }
      expect(find.byKey(const Key('stage_tempo_panel')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/tracks_tempo_panel_$scene.png'),
      );
      if (scene == 'tap_too_slow') notices.clear(AppNoticeId.tempoRefused);
      // The ? after Hear click (SEG-290).
      if (scene != 'spanish') return;
      final l10n = lookupAppLocalizations(const Locale('es'));
      await tester.tap(find.byKey(Key('explain_${l10n.loopTempoHearClick}')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/tracks_tempo_panel_explain_$scene.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // SEG-194: a running count-in counts down in the top bar, in place of the
  // session name (STAGE / Count-in).
  testWidgets('a count-in in the top bar', (tester) async {
    seed(
      const LooperState(
        status: EngineStatus(
          isConnected: true,
          devicePresent: true,
          deviceName: 'Segno',
          sampleRate: 48000,
          inputChannels: 2,
          outputChannels: 2,
        ),
        transport: TransportState(
          tempoBpm: 84,
          tempoSource: TempoSource.manual,
          countingIn: true,
          countInBeatsLeft: 4,
        ),
        tracks: [
          Track(),
          Track(channel: 1),
          Track(channel: 2),
          Track(channel: 3),
        ],
      ),
    );
    await pump(tester);
    expect(find.byKey(const Key('stage_count_in')), findsOneWidget);
    await expectLater(
      find.byType(TracksView),
      matchesGoldenFile('goldens/tracks_count_in.png'),
    );
  }, skip: !rendersScreenshots);

  // SEG-232: what the band says left of the tempo, and the backing panel
  // (Backing: playing on the stage, Backing: the backing panel, Performance
  // recording: recording and saving).
  const groove = BackingItem(digest: 'a', name: 'Groove in A');
  const backingFiles = BackingState(
    prepared: [
      groove,
      BackingItem(digest: 'b', name: 'Slow blues in E'),
      BackingItem(digest: 'c', name: 'Old take'),
    ],
    loaded: groove,
    selected: 'b',
    missing: {'c'},
    lengths: {'b': Duration(minutes: 4, seconds: 5)},
    player: BackingPlayerState(
      transport: BackingTransport.playing,
      position: 72 * 48000,
      frames: 220 * 48000,
      sampleRate: 48000,
    ),
  );
  const stageWithFour = LooperState(
    status: EngineStatus(
      isConnected: true,
      devicePresent: true,
      deviceName: 'Segno',
      sampleRate: 48000,
      inputChannels: 2,
      outputChannels: 4,
    ),
    outputBusCount: 2,
    transport: TransportState(tempoBpm: 84, tempoSource: TempoSource.manual),
    tracks: [
      Track(state: TrackState.playing, lengthFrames: 96000),
      Track(channel: 1),
      Track(channel: 2),
      Track(channel: 3),
    ],
  );
  // SEG-60: the Backing foot mode, with six files on two pages.
  for (final scene in const [
    'playing',
    'paused',
    'page',
    'loading',
    'nothing',
    'empty',
    'spanish',
  ]) {
    testWidgets('the foot Backing mode: $scene', (tester) async {
      seed(stageWithFour);
      const empty = BackingState();
      final files = backingFiles.copyWith(
        prepared: const [
          groove,
          BackingItem(digest: 'b', name: 'Slow blues in E'),
          BackingItem(digest: 'c', name: 'Old take'),
          BackingItem(digest: 'd', name: 'Evening lights, long version.wav'),
          BackingItem(digest: 'e', name: 'Encore'),
          BackingItem(digest: 'f', name: 'Walk-out music'),
        ],
        lengths: const {
          'a': Duration(minutes: 3, seconds: 40),
          'b': Duration(minutes: 4, seconds: 5),
          'd': Duration(minutes: 12, seconds: 31),
          'e': Duration(minutes: 2, seconds: 58),
          'f': Duration(seconds: 45),
        },
        player: backingFiles.player.copyWith(loaded: 'a'),
      );
      final state = switch (scene) {
        'paused' => files.copyWith(
          selected: 'a',
          player: files.player.copyWith(transport: BackingTransport.paused),
        ),
        'loading' => files.copyWith(
          player: files.player.copyWith(loading: 'b'),
        ),
        'nothing' => files.copyWith(
          selected: 'a',
          clearLoaded: true,
          player: const BackingPlayerState(sampleRate: 48000),
        ),
        'empty' => empty,
        _ => files,
      };
      backing = stageBacking(BackingCubitState(backing: state));
      backingMix = stageBackingMix(
        const BackingMixState(
          mix: BackingMix(end: BackingEnd.repeat),
          mixReady: true,
          clickPanReady: true,
        ),
      );
      control.emit(
        ControlState(
          mode: InteractionMode.backing,
          footBackingPage: scene == 'page' ? 1 : 0,
        ),
      );
      await pump(
        tester,
        locale: scene == 'spanish' ? const Locale('es') : null,
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/foot_backing_$scene.png'),
      );
    }, skip: !rendersScreenshots);
  }

  for (final scene in const [
    'backing',
    'backing_panel',
    'backing_panel_es',
    'backing_panel_es_large',
    'backing_panel_empty',
    'backing_panel_long',
    'backing_panel_drag',
    'backing_panel_clear',
    'backing_panel_remove',
    'backing_panel_remove_es_large',
    'rec',
    'rec_low_space',
    'rec_dropouts',
    'rec_warnings_backing',
    'rec_warnings_es',
    'rec_warnings_message',
    'rec_warnings_message_es',
    'effects_failed',
    'effects_failed_es',
    'effects_failed_large',
    'rec_warnings_message_backing',
    'saving',
    'menu_empty',
    'menu_empty_es',
    'menu_backing',
    'menu_backing_es',
  ]) {
    testWidgets('the band: $scene', (tester) async {
      seed(stageWithFour);
      if (scene.startsWith('backing') ||
          scene.startsWith('menu_backing') ||
          (scene.startsWith('rec') && scene.endsWith('_backing'))) {
        backing = stageBacking(
          BackingCubitState(
            backing: switch (scene) {
              'backing_panel_empty' => const BackingState(),
              'backing_panel_long' ||
              'backing_panel_drag' => backingFiles.copyWith(
                prepared: const [
                  groove,
                  BackingItem(digest: 'b', name: 'Slow blues in E'),
                  BackingItem(digest: 'c', name: 'Old take'),
                  BackingItem(
                    digest: 'd',
                    name:
                        'Evening lights, the long version with the '
                        'strings.wav',
                  ),
                  BackingItem(digest: 'e', name: 'Encore'),
                  BackingItem(digest: 'f', name: 'Walk-out music'),
                ],
                lengths: const {
                  'b': Duration(minutes: 4, seconds: 5),
                  'd': Duration(minutes: 12, seconds: 30),
                },
              ),
              _ => backingFiles,
            },
          ),
        );
        backingMix = stageBackingMix(
          const BackingMixState(
            mix: BackingMix(outputMask: 0x3),
            mixReady: true,
          ),
        );
      }
      if (scene.startsWith('rec') || scene == 'saving') {
        when(() => performanceRecorder.state).thenReturn(
          scene.startsWith('rec')
              ? PerformanceRecorderArmed(
                  elapsed: const Duration(minutes: 3, seconds: 42),
                  overrun: scene != 'rec' && scene != 'rec_low_space',
                  lowDiskWarning: scene != 'rec' && scene != 'rec_dropouts',
                )
              : const PerformanceRecorderRendering(percent: 64),
        );
      }
      await pump(
        tester,
        locale: scene.contains('_es') ? const Locale('es') : null,
        largeText: scene.endsWith('_large'),
      );
      if (scene.startsWith('effects_failed')) {
        notices.show(fxCatalogueFailedNotice(() {}));
        for (var frame = 0; frame < 60; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      }
      if (scene.startsWith('rec_warnings_message')) {
        notices.raise(
          Notice(
            id: 'lost',
            tone: NoticeTone.critical,
            title: (l10n) => l10n.deviceLostNamedBanner('Scarlett 4i4'),
            action: NoticeAction(
              label: (l10n) => l10n.deviceLostBannerAction,
              onPressed: () {},
            ),
          ),
        );
        for (var frame = 0; frame < 60; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        // The message is clear of the timer, with a backing pill too.
        expect(
          tester.getRect(find.byKey(const Key('stage_rec_timer'))).left -
              tester.getRect(find.byKey(const Key('notice_bar_lost'))).right,
          greaterThanOrEqualTo(24),
        );
      }
      if (scene.startsWith('backing_panel')) {
        StageBackingPanelHost.show();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(const Key('stage_backing_panel')), findsOneWidget);
      }
      final asks = scene.startsWith('backing_panel_clear')
          ? 'stage_backing_clear'
          : scene.startsWith('backing_panel_remove')
          ? 'stage_backing_remove_1'
          : null;
      if (asks != null) {
        await tester.tap(find.byKey(Key(asks)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      }
      if (scene == 'backing_panel_drag') {
        final drag = await tester.startGesture(
          tester.getCenter(find.byType(ReorderGrip).first),
        );
        addTearDown(drag.cancel);
        for (var step = 0; step < 9; step++) {
          await tester.pump(const Duration(milliseconds: 50));
          await drag.moveBy(const Offset(0, 10));
        }
        await tester.pump(const Duration(milliseconds: 300));
      }
      if (scene.startsWith('menu')) {
        // The menu's two cards: Record performance and Backing track.
        await tester.tap(find.byKey(const Key('stage_menu_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/tracks_band_$scene.png'),
      );
      // Ends its countdown with the test.
      notices.clear(AppNoticeId.fxCatalogue);
    }, skip: !rendersScreenshots);
  }

  // SEG-308: the instrument the keyboard plays, and the panel that changes it.
  for (final scene in const [
    'one',
    'two',
    'panel',
    'panel_es',
    'panel_full',
    'backing',
    'message',
    'pressed',
    'edited',
    'edited_long_es',
  ]) {
    testWidgets('the keyboard: $scene', (tester) async {
      seed(stageWithFour);
      Instrument instrument(String name, int slot, {bool layer = false}) =>
          Instrument(
            id: '$slot',
            slot: slot,
            name: name,
            sound: const PatchSound(id: 'piano', params: [50, 50, 50]),
            midi: MidiNoteInput(enabled: true, layer: layer, deviceId: 'kb'),
          );
      played = [
        instrument('Azizam Bass', 0),
        if (scene != 'one') instrument('Azizam Lead', 1),
        if (scene.startsWith('panel')) instrument('Drum pads', 2, layer: true),
        if (scene == 'panel_full')
          for (var slot = 3; slot < 8; slot++)
            instrument('A long instrument name that is cut short $slot', slot),
      ];
      if (scene.startsWith('edited')) {
        final name = scene == 'edited' ? 'Evening loop' : _longSession;
        when(() => session.state).thenReturn(
          SessionState(
            currentSessionId: 's-1',
            currentSessionName: name,
            sessions: [SessionSummary(id: 's-1', name: name)],
            edited: true,
          ),
        );
      }
      if (scene == 'backing') {
        backing = stageBacking(const BackingCubitState(backing: backingFiles));
        backingMix = stageBackingMix(
          const BackingMixState(
            mix: BackingMix(outputMask: 0x3),
            mixReady: true,
          ),
        );
      }
      await pump(
        tester,
        locale: scene.endsWith('_es') ? const Locale('es') : null,
      );
      if (scene.startsWith('panel')) {
        await tester.tap(find.byKey(const Key('stage_keyboard_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
      }
      if (scene == 'message') {
        notices.show(fxCatalogueFailedNotice(() {}));
        for (var frame = 0; frame < 60; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      }
      // SEG-346: just after Next instrument from an external pedal or a MIDI
      // control.
      if (scene == 'pressed') {
        final events = StreamController<ExternalFeedback>();
        final presenter = ExternalFeedbackNotices(
          feedback: events.stream,
          notices: notices,
          trackNames: () => tracks.state.names,
          rig: () => control.state.rig,
          fadeUnit: () => FadeUnit.loops,
        );
        addTearDown(() async {
          await presenter.close();
          await events.close();
        });
        instruments.choose('1');
        events.add(
          ExternalFeedback(
            actions: const [
              ExternalActionResult(
                CommandAction(ControlCommand.instrumentNext),
                [],
              ),
            ],
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/tracks_keyboard_$scene.png'),
      );
      notices
        ..clear(AppNoticeId.fxCatalogue)
        ..clear(AppNoticeId.externalInstrument);
    }, skip: !rendersScreenshots);
  }

  // SEG-309: the set being played, under the session name.
  for (final scene in const ['song', 'last', 'waiting', 'waiting_es', 'mute']) {
    testWidgets('a set: $scene', (tester) async {
      seed(stageWithFour);
      control.setSessionCatalogue(
        FootSessionCatalogue(
          sessions: const [
            FootSessionEntry(id: 'a', name: 'Shape of You'),
            FootSessionEntry(id: 'b', name: 'Azizam'),
            FootSessionEntry(id: 'c', name: 'Sapphire'),
          ],
          openId: 'b',
          setlist: FootSetlist(
            name: 'Friday gig',
            songs: scene == 'last'
                ? const ['a', 'c', 'b']
                : const ['a', 'b', 'c'],
            now: 'b',
            waiting: scene.startsWith('waiting') ? 'c' : null,
          ),
        ),
      );
      if (scene == 'mute') control.setMode(InteractionMode.mute);
      await pump(
        tester,
        locale: scene.endsWith('_es') ? const Locale('es') : null,
      );
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/tracks_set_$scene.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // SEG-232: the saved take and a stop on its own, said in the band's
  // centre with the session name kept at the edge (Performance recording:
  // saved, auto-stop).
  for (final (scene, locale, reason) in [
    ('saved', null, null),
    ('es_saved', const Locale('es'), null),
    for (final reason in PerformanceStopReason.values) ...[
      ('stopped_${reason.name}', null, reason),
      ('es_stopped_${reason.name}', const Locale('es'), reason),
    ],
  ]) {
    final saved = reason == null;
    testWidgets('the band: $scene', (tester) async {
      seed(stageWithFour);
      final states = StreamController<PerformanceRecorderState>();
      addTearDown(states.close);
      whenListen(
        performanceRecorder,
        states.stream,
        initialState: saved
            ? const PerformanceRecorderRendering(percent: 100)
            : const PerformanceRecorderIdle(),
      );
      await pump(tester, locale: locale);
      if (saved) {
        states.add(
          const PerformanceRecorderCompleted(
            PerformanceRecordDone('/a/take'),
            duration: Duration(minutes: 6, seconds: 12),
            tracks: [
              DawTrack(
                name: 'T1',
                group: DawGroup(name: 'Track 1'),
              ),
              DawTrack(
                name: 'T2',
                group: DawGroup(name: 'Track 2'),
              ),
              DawTrack(
                name: 'T3',
                group: DawGroup(name: 'Track 3'),
              ),
              DawTrack(
                name: 'T4',
                group: DawGroup(name: 'Track 4'),
              ),
            ],
          ),
        );
      } else {
        notices.show(
          Notice(
            id: AppNoticeId.performance,
            tone: NoticeTone.warning,
            title: (l10n) => perfStoppedTitle(l10n, reason),
            body: reason == PerformanceStopReason.idle
                ? (l10n) => l10n.perfStoppedKept
                : null,
            action: NoticeAction(
              label: (l10n) => l10n.stageLibrary,
              onPressed: () {},
            ),
            explains: true,
          ),
        );
      }
      // The SAVING pill goes first, then the message comes up.
      for (var frame = 0; frame < 60; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.byKey(const Key('stage_session_name')), findsOneWidget);
      if (saved && locale == null) {
        // Too long for one line: the facts take a second line, and the
        // Library button stays (part 3's band rule).
        expect(
          find.textContaining('6:12 · 4 tracks', findRichText: true),
          findsOneWidget,
        );
        expect(find.text('Library'), findsOneWidget);
      }
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/tracks_band_$scene.png'),
      );
      await tester.pump(const Duration(seconds: 12));
    }, skip: !rendersScreenshots);
  }

  // SEG-232: the part's animations at 60 frames a second, one folder each,
  // for the review videos: the tempo panel and the backing panel opening
  // and closing, the REC timer through saving, and a count-in's beats.
  group('the tempo and recording animations, frame by frame', () {
    const tick = Duration(microseconds: 16667);
    late int index;
    late String folder;
    Future<void> run(WidgetTester tester, int frames) async {
      for (var i = 0; i < frames; i++) {
        await tester.pump(tick);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
            'goldens/$folder/frame_${(index++).toString().padLeft(4, '0')}'
            '.png',
          ),
        );
      }
    }

    setUp(() => index = 0);

    testWidgets('the tempo panel', (tester) async {
      folder = 'anim_tempo';
      seed(stageWithFour);
      await pump(tester, animations: true);
      await run(tester, 12);
      await tester.tap(find.byKey(const Key('stage_band_bpm')));
      await run(tester, 50);
      await tester.tap(find.byKey(const Key('stage_tempo_done')));
      await run(tester, 24);
    }, skip: !rendersScreenshots);

    testWidgets('the backing panel', (tester) async {
      folder = 'anim_backing';
      seed(stageWithFour);
      backing = stageBacking(const BackingCubitState(backing: backingFiles));
      await pump(tester, animations: true);
      await run(tester, 12);
      // From the menu's Backing track: the menu closes as the panel opens.
      await tester.tap(find.byKey(const Key('stage_menu_button')));
      await run(tester, 30);
      await tester.tap(find.byKey(const Key('stage_menu_backing')));
      await run(tester, 50);
      await tester.tap(find.byKey(const Key('stage_backing_done')));
      await run(tester, 24);
    }, skip: !rendersScreenshots);

    testWidgets('the REC timer', (tester) async {
      folder = 'anim_rec';
      seed(stageWithFour);
      final states = StreamController<PerformanceRecorderState>();
      addTearDown(states.close);
      whenListen(
        performanceRecorder,
        states.stream,
        initialState: const PerformanceRecorderIdle(),
      );
      await pump(tester, animations: true);
      await run(tester, 12);
      for (final second in [0, 1, 2]) {
        states.add(
          PerformanceRecorderArmed(
            elapsed: Duration(minutes: 3, seconds: 40 + second),
            overrun: false,
          ),
        );
        await run(tester, second == 0 ? 30 : 20);
      }
      states.add(
        const PerformanceRecorderFinalizing(
          elapsed: Duration(minutes: 3, seconds: 42),
        ),
      );
      await run(tester, 30);
      for (final percent in [0, 20, 45, 64, 85, 100]) {
        states.add(PerformanceRecorderRendering(percent: percent));
        await run(tester, 12);
      }
      states.add(
        const PerformanceRecorderCompleted(
          PerformanceRecordDone('/a/take'),
          duration: Duration(minutes: 3, seconds: 42),
          tracks: [
            DawTrack(
              name: 'T1',
              group: DawGroup(name: 'Track 1'),
            ),
            DawTrack(
              name: 'T2',
              group: DawGroup(name: 'Track 2'),
            ),
            DawTrack(
              name: 'T3',
              group: DawGroup(name: 'Track 3'),
            ),
            DawTrack(
              name: 'T4',
              group: DawGroup(name: 'Track 4'),
            ),
          ],
        ),
      );
      await run(tester, 120);
      // The saved message's time in the band.
      await tester.pump(const Duration(seconds: 10));
    }, skip: !rendersScreenshots);

    // SEG-242: the backing pill makes way for a message, then takes its
    // width back.
    testWidgets('the backing pill and a message', (tester) async {
      folder = 'anim_backing_message';
      seed(stageWithFour);
      backing = stageBacking(const BackingCubitState(backing: backingFiles));
      await pump(tester, animations: true);
      await run(tester, 30);
      notices.raise(
        Notice(
          id: 'lost',
          tone: NoticeTone.critical,
          title: (_) => 'Audio device lost',
        ),
      );
      await run(tester, 60);
      notices.clear('lost');
      await run(tester, 60);
    }, skip: !rendersScreenshots);

    // SEG-242: the saving pill for a save over at once and for one of about
    // three seconds, polled every 200 ms as the recorder does.
    for (final (name, polls) in const [('instant', 0), ('three_s', 15)]) {
      testWidgets('the saving pill: $name', (tester) async {
        folder = 'anim_saving_$name';
        seed(stageWithFour);
        final states = StreamController<PerformanceRecorderState>();
        addTearDown(states.close);
        whenListen(
          performanceRecorder,
          states.stream,
          initialState: const PerformanceRecorderIdle(),
        );
        await pump(tester, animations: true);
        const elapsed = Duration(minutes: 3, seconds: 42);
        states.add(
          const PerformanceRecorderArmed(elapsed: elapsed, overrun: false),
        );
        await run(tester, 45);
        states.add(const PerformanceRecorderFinalizing(elapsed: elapsed));
        await run(tester, 2);
        for (var poll = 0; poll <= polls; poll++) {
          states.add(
            PerformanceRecorderRendering(
              percent: polls == 0 ? 100 : 100 * poll ~/ polls,
            ),
          );
          await run(tester, polls == 0 ? 1 : 12);
        }
        states.add(
          const PerformanceRecorderCompleted(
            PerformanceRecordDone('/a/take'),
            duration: elapsed,
            tracks: [
              DawTrack(
                name: 'T1',
                group: DawGroup(name: 'Track 1'),
              ),
            ],
          ),
        );
        await run(tester, polls == 0 ? 170 : 100);
        // The saved message's time in the band.
        await tester.pump(const Duration(seconds: 10));
      }, skip: !rendersScreenshots);
    }

    testWidgets('a count-in', (tester) async {
      folder = 'anim_count_in';
      final states = StreamController<LooperState>();
      addTearDown(states.close);
      seed(stageWithFour);
      whenListen(bloc, states.stream, initialState: stageWithFour);
      await pump(tester, animations: true);
      await run(tester, 12);
      for (var left = 8; left >= 1; left--) {
        states.add(
          LooperState(
            status: stageWithFour.status,
            transport: TransportState(
              tempoBpm: 84,
              tempoSource: TempoSource.manual,
              countingIn: true,
              countInBeatsLeft: left,
            ),
            tracks: stageWithFour.tracks,
          ),
        );
        await run(tester, 12);
      }
      states.add(stageWithFour);
      await run(tester, 24);
    }, skip: !rendersScreenshots);
  });

  // SEG-228: the band's animations at 60 frames a second, for the review
  // video: the menu opening (160 ms) and closing (120 ms), locking, a touch
  // on the locked stage, a hold let go early (the fill empties in 150 ms),
  // and the one-second hold that unlocks.
  testWidgets('the stage animations, frame by frame', (tester) async {
    seed(
      const LooperState(
        transport: TransportState(
          tempoBpm: 84,
          tempoSource: TempoSource.manual,
        ),
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 96000),
          Track(channel: 1, state: TrackState.playing, lengthFrames: 96000),
          Track(channel: 2),
          Track(channel: 3),
        ],
      ),
    );
    await pump(tester, animations: true);
    var index = 0;
    const tick = Duration(microseconds: 16667);
    Future<void> frame() => expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(
        'goldens/anim/frame_${(index++).toString().padLeft(4, '0')}.png',
      ),
    );
    Future<void> run(int frames) async {
      for (var i = 0; i < frames; i++) {
        await tester.pump(tick);
        await frame();
      }
    }

    await run(20);
    // Open, and rest on it.
    final menu = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('stage_menu_button'))),
    );
    await run(6);
    await menu.up();
    await run(50);
    // Close with the cross.
    await tester.tap(find.byKey(const Key('stage_menu_button')));
    await run(30);
    // Lock, then touch the stage.
    await tester.tap(find.byKey(const Key('stage_lock')));
    await run(30);
    await tester.tapAt(const Offset(700, 600));
    await run(60);
    // A hold let go after half a second.
    final early = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('stage_unlock'))),
    );
    await run(30);
    await early.up();
    await run(30);
    // The full hold.
    final hold = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('stage_unlock'))),
    );
    await run(64);
    await hold.up();
    await run(40);
  }, skip: !rendersScreenshots);

  // SEG-229: the queued action blinking on the beat at 120 BPM (on for
  // the first half of each beat, dim for the second), 60 frames a second
  // for the review video.
  testWidgets('the queued cue blinking, frame by frame', (tester) async {
    seed(
      const LooperState(
        transport: TransportState(
          tempoBpm: 120,
          tempoSource: TempoSource.manual,
        ),
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 96000),
          Track(channel: 1, pending: true),
          Track(channel: 2),
          Track(channel: 3),
        ],
      ),
    );
    await pump(tester, animations: true);
    const tick = Duration(microseconds: 16667);
    for (var index = 0; index < 120; index++) {
      await tester.pump(tick);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile(
          'goldens/anim_queued/frame_${index.toString().padLeft(4, '0')}.png',
        ),
      );
    }
  }, skip: !rendersScreenshots);

  // `Top band: icon Lock`: the lock button at 60 frames a second, for the
  // review video: Lock turning into the white square, a hold let go early
  // (the fill drains, then the pill shrinks back), and the full hold that
  // unlocks.
  testWidgets('the lock button, frame by frame', (tester) async {
    seed(
      const LooperState(
        transport: TransportState(
          tempoBpm: 84,
          tempoSource: TempoSource.manual,
        ),
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 96000),
          Track(channel: 1, state: TrackState.playing, lengthFrames: 96000),
          Track(channel: 2),
          Track(channel: 3),
        ],
      ),
    );
    await pump(tester, animations: true);
    var index = 0;
    const tick = Duration(microseconds: 16667);
    Future<void> run(int frames) async {
      for (var i = 0; i < frames; i++) {
        await tester.pump(tick);
        await expectLater(
          find.byKey(const Key('stage_top_bar')),
          matchesGoldenFile(
            'goldens/anim_lock/frame_${(index++).toString().padLeft(4, '0')}'
            '.png',
          ),
        );
      }
    }

    await run(20);
    final lock = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('stage_lock'))),
    );
    await run(6);
    await lock.up();
    await run(40);
    // A hold let go after half a second.
    final early = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('stage_unlock'))),
    );
    await run(30);
    await early.up();
    await run(40);
    // The full hold.
    final hold = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('stage_unlock'))),
    );
    await run(64);
    await hold.up();
    await run(40);
  }, skip: !rendersScreenshots);

  // SEG-228: the menu over the stage and the locked stage (STAGE / Menu,
  // STAGE / Locked).
  for (final scene in ['menu', 'menu_spanish', 'locked', 'held']) {
    testWidgets('the stage: $scene', (tester) async {
      seed(
        const LooperState(
          status: EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          transport: TransportState(
            tempoBpm: 96,
            tempoSource: TempoSource.manual,
          ),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 96000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 96000),
            Track(channel: 2),
            Track(channel: 3),
          ],
        ),
      );
      await pump(
        tester,
        locale: scene == 'menu_spanish' ? const Locale('es') : null,
      );
      if (scene.startsWith('menu')) {
        await tester.tap(find.byKey(const Key('stage_menu_button')));
      } else {
        await tester.tap(find.byKey(const Key('stage_lock')));
        await tester.pump();
        if (scene == 'locked') await tester.tapAt(const Offset(900, 700));
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // Held: the pill open and a little over half filled, the board's 55%.
      TestGesture? hold;
      if (scene == 'held') {
        hold = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('stage_unlock'))),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 550));
      }
      // The menu draws in the app's overlay, above the stage.
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/tracks_stage_$scene.png'),
      );
      if (scene == 'locked') await tester.pump(const Duration(seconds: 2));
      if (hold != null) {
        await hold.up();
        await tester.pumpAndSettle();
      }
    }, skip: !rendersScreenshots);
  }

  // #1936: a track that records, or is the empty track Record/Play records
  // next, meters its input (MAIN VIEWS / First recording); an overdubbing
  // one meters the louder of its loop and its input (#1955).
  for (final scene in ['recording', 'empty_selected', 'overdubbing']) {
    testWidgets('the meter follows the input: $scene', (tester) async {
      const status = EngineStatus(
        isConnected: true,
        devicePresent: true,
        deviceName: 'Segno',
        sampleRate: 48000,
        inputChannels: 2,
        outputChannels: 2,
      );
      levels(
        MeterLevels(
          tracks: [
            const TrackLevels(peak: 0.4, input: 0.3),
            const TrackLevels(peak: 0.7, input: 0.3),
            const TrackLevels(peak: 0.8, input: 0.3),
            if (scene == 'overdubbing')
              const TrackLevels(peak: 0.35, input: 0.6)
            else
              const TrackLevels(input: 0.3),
          ],
        ),
      );
      seed(
        LooperState(
          status: status,
          tracks: [
            const Track(state: TrackState.playing, lengthFrames: 96000),
            const Track(
              channel: 1,
              state: TrackState.playing,
              lengthFrames: 96000,
            ),
            const Track(
              channel: 2,
              state: TrackState.playing,
              lengthFrames: 96000,
            ),
            Track(
              channel: 3,
              state: switch (scene) {
                'recording' => TrackState.recording,
                'overdubbing' => TrackState.overdubbing,
                _ => TrackState.empty,
              },
              lengthFrames: scene == 'empty_selected' ? 0 : 48000,
            ),
          ],
        ),
      );
      control.selectTrack(3);
      await pump(tester);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/tracks_input_meter_$scene.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // #1936 part 2: a recording take counts toward its end, or shows the time
  // a free take has run, in every track view.
  for (final scene in ['target', 'free', 'estimate', 'estimate_es']) {
    for (final view in TrackView.values) {
      testWidgets('a recording take counts: $scene, ${view.name} view', (
        tester,
      ) async {
        const sampleRate = 48000;
        // 120 BPM: a 96000-frame bar, so a 4-bar preset ends at 384000.
        final target = scene == 'target';
        levels(
          const MeterLevels(
            tracks: [
              TrackLevels(peak: 0.4),
              TrackLevels(peak: 0.7),
              TrackLevels(peak: 0.8),
              TrackLevels(input: 0.3),
            ],
          ),
        );
        when(() => repository.playhead).thenReturn(
          Playhead(
            // #1936 part 5: a free take the analysis is sure of, at 120.
            tempoEstimateBpm: scene.startsWith('estimate') ? 120 : 0,
            tempoEstimateTrack: 3,
            tracks: [0.3, 0.6, 0.8, if (target) 150000 / 384000 else 0],
            captures: [
              TakeCapture.none,
              TakeCapture.none,
              TakeCapture.none,
              TakeCapture(
                frames: target ? 150000 : 7 * sampleRate + 100,
                targetFrames: target ? 384000 : 0,
              ),
            ],
          ),
        );
        seed(
          LooperState(
            status: const EngineStatus(
              isConnected: true,
              devicePresent: true,
              deviceName: 'Segno',
              sampleRate: sampleRate,
              inputChannels: 2,
              outputChannels: 2,
            ),
            transport: target
                ? const TransportState(
                    tempoBpm: 120,
                    tempoSource: TempoSource.manual,
                  )
                : const TransportState(),
            tracks: const [
              Track(state: TrackState.playing, lengthFrames: 96000),
              Track(channel: 1, state: TrackState.playing, lengthFrames: 96000),
              Track(channel: 2, state: TrackState.playing, lengthFrames: 96000),
              Track(
                channel: 3,
                state: TrackState.recording,
                lengthFrames: 150000,
              ),
            ],
          ),
        );
        control.selectTrack(3);
        await appearance.choose(appearance.state.copyWith(trackView: view));
        await pump(
          tester,
          locale: scene.endsWith('_es') ? const Locale('es') : null,
        );
        await expectLater(
          find.byType(TracksView),
          matchesGoldenFile('goldens/tracks_take_${scene}_${view.name}.png'),
        );
      }, skip: !rendersScreenshots);
    }
  }

  // SEG-245: one block for each bar of an open take, past four and past the
  // sixteen the row holds, on the stage and in a foot mode.
  LooperState openTakes() => LooperState(
    status: const EngineStatus(
      isConnected: true,
      devicePresent: true,
      deviceName: 'Segno',
      sampleRate: 48000,
      inputChannels: 2,
      outputChannels: 2,
    ),
    transport: const TransportState(
      tempoBpm: 120,
      tempoSource: TempoSource.manual,
    ),
    tracks: [
      for (var channel = 0; channel < 4; channel++)
        Track(
          channel: channel,
          state: TrackState.recording,
          lengthFrames: 96000,
        ),
    ],
  );
  const openTakePlayhead = Playhead(
    captures: [
      TakeCapture(frames: 38400),
      TakeCapture(frames: 336000),
      TakeCapture(frames: 432000),
      TakeCapture(frames: 1584000),
    ],
  );

  for (final view in TrackView.values) {
    testWidgets('open takes in bars 1, 4, 5 and 17, ${view.name} view', (
      tester,
    ) async {
      levels(
        const MeterLevels(
          tracks: [
            TrackLevels(input: 0.3),
            TrackLevels(input: 0.4),
            TrackLevels(input: 0.5),
            TrackLevels(input: 0.4),
          ],
        ),
      );
      when(() => repository.playhead).thenReturn(openTakePlayhead);
      seed(openTakes());
      await appearance.choose(appearance.state.copyWith(trackView: view));
      await pump(tester);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/tracks_take_open_${view.name}.png'),
      );
    }, skip: !rendersScreenshots);
  }

  testWidgets('open takes in a foot mode', (tester) async {
    when(() => repository.playhead).thenReturn(openTakePlayhead);
    seed(openTakes());
    control.setMode(InteractionMode.reverse);
    await pump(tester);
    await expectLater(
      find.byType(TracksView),
      matchesGoldenFile('goldens/tracks_take_open_foot.png'),
    );
  }, skip: !rendersScreenshots);

  // SEG-245: a take's bars joining, 60 frames a second, for the review
  // video: from its first bar into its sixth at 120 BPM.
  testWidgets("a take's bars joining, frame by frame", (tester) async {
    const rate = 48000;
    const perFrame = rate ~/ 60;
    final playheads = StreamController<Playhead>.broadcast();
    addTearDown(playheads.close);
    Playhead at(int frame) =>
        Playhead(captures: [TakeCapture(frames: rate + frame * perFrame)]);
    when(() => repository.playheads).thenAnswer((_) => playheads.stream);
    when(() => repository.playhead).thenReturn(at(0));
    levels(const MeterLevels(tracks: [TrackLevels(input: 0.4)]));
    seed(
      const LooperState(
        status: EngineStatus(
          isConnected: true,
          devicePresent: true,
          deviceName: 'Segno',
          sampleRate: rate,
          inputChannels: 2,
          outputChannels: 2,
        ),
        transport: TransportState(
          tempoBpm: 120,
          tempoSource: TempoSource.manual,
        ),
        tracks: [
          Track(state: TrackState.recording, lengthFrames: rate),
          Track(channel: 1),
          Track(channel: 2),
          Track(channel: 3),
        ],
      ),
    );
    await pump(tester, animations: true);
    const tick = Duration(microseconds: 16667);
    for (var index = 0; index < 570; index++) {
      playheads.add(at(index));
      await tester.pump(Duration.zero);
      await tester.pump(tick);
      await expectLater(
        find.byKey(const Key('tracks_column_0')),
        matchesGoldenFile(
          'goldens/anim_take/frame_${index.toString().padLeft(4, '0')}.png',
        ),
      );
    }
  }, skip: !rendersScreenshots);

  // SEG-247: takes beside a playing 4-bar loop share its bar edges: one in
  // the loop's third bar, one in its second lap, and one pressed at bar 3.
  for (final view in TrackView.values) {
    testWidgets('takes beside a playing loop, ${view.name} view', (
      tester,
    ) async {
      const loop = 384000;
      const head = loop * 5 ~/ 8;
      TakeCapture take(int place, {int pressed = 0}) => TakeCapture(
        frames: place - pressed,
        loopFrames: loop,
        placeFrames: place,
      );
      levels(
        const MeterLevels(
          tracks: [
            TrackLevels(peak: 0.6),
            TrackLevels(input: 0.5),
            TrackLevels(input: 0.4),
            TrackLevels(input: 0.3),
          ],
        ),
      );
      when(() => repository.playhead).thenReturn(
        Playhead(
          tracks: const [head / loop, head / loop, (loop + head) / loop / 2, 0],
          captures: [
            TakeCapture.none,
            take(head),
            take(loop + head),
            take(head, pressed: loop ~/ 2),
          ],
        ),
      );
      seed(
        LooperState(
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          transport: const TransportState(
            tempoBpm: 120,
            tempoSource: TempoSource.manual,
            masterLengthFrames: loop,
            loopBars: 4,
          ),
          tracks: [
            const Track(state: TrackState.playing, lengthFrames: loop),
            for (var channel = 1; channel < 4; channel++)
              Track(
                channel: channel,
                state: TrackState.recording,
                lengthFrames: head,
              ),
          ],
        ),
      );
      await appearance.choose(appearance.state.copyWith(trackView: view));
      await pump(tester);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/tracks_take_beside_${view.name}.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // SEG-247: a take beside a playing 4-bar loop going into its second lap, 60
  // frames a second at 120 BPM, for the review video.
  testWidgets('a take going into its second lap, frame by frame', (
    tester,
  ) async {
    const loop = 384000;
    const from = loop - 48000;
    final playheads = StreamController<Playhead>.broadcast();
    addTearDown(playheads.close);
    Playhead at(int frame) {
      final place = from + frame * 800;
      final take = TakeCapture(
        frames: place,
        loopFrames: loop,
        placeFrames: place,
      );
      return Playhead(
        tracks: [(place % loop) / loop, place / take.spanFrames],
        captures: [TakeCapture.none, take],
      );
    }

    when(() => repository.playheads).thenAnswer((_) => playheads.stream);
    when(() => repository.playhead).thenReturn(at(0));
    levels(
      const MeterLevels(
        tracks: [TrackLevels(peak: 0.6), TrackLevels(input: 0.4)],
      ),
    );
    seed(
      const LooperState(
        status: EngineStatus(
          isConnected: true,
          devicePresent: true,
          deviceName: 'Segno',
          sampleRate: 48000,
          inputChannels: 2,
          outputChannels: 2,
        ),
        transport: TransportState(
          tempoBpm: 120,
          tempoSource: TempoSource.manual,
          masterLengthFrames: loop,
          loopBars: 4,
        ),
        tracks: [
          Track(state: TrackState.playing, lengthFrames: loop),
          Track(channel: 1, state: TrackState.recording, lengthFrames: loop),
          Track(channel: 2),
          Track(channel: 3),
        ],
      ),
    );
    await pump(tester, animations: true);
    for (var index = 0; index < 180; index++) {
      playheads.add(at(index));
      await tester.pump(Duration.zero);
      await tester.pump(const Duration(microseconds: 16667));
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile(
          'goldens/anim_take_lap/frame_${index.toString().padLeft(4, '0')}.png',
        ),
      );
    }
  }, skip: !rendersScreenshots);

  // SEG-202: a take pressed half way through a running loop draws its
  // waveform and its bar where it plays in the loop.
  for (final view in TrackView.values) {
    testWidgets('a take pressed half way through the loop, ${view.name} view', (
      tester,
    ) async {
      const loop = 384000;
      const press = loop ~/ 2;
      const head = loop * 3 ~/ 4;
      double shape(int i) => 0.25 + 0.6 * (1 - (i % 32) / 32);
      when(() => repository.readTrackWaveform(any())).thenAnswer((call) {
        final recording = call.positionalArguments.single == 1;
        return Float32List.fromList([
          for (var i = 0; i < 512; i++)
            if (!recording || (i >= 256 && i < 384)) shape(i) else 0,
        ]);
      });
      levels(
        const MeterLevels(
          tracks: [TrackLevels(peak: 0.6), TrackLevels(input: 0.5)],
        ),
      );
      when(() => repository.playhead).thenReturn(
        const Playhead(
          tracks: [head / loop, head / loop],
          captures: [
            TakeCapture.none,
            TakeCapture(
              frames: head - press,
              targetFrames: loop,
              vizPoints: 512,
              loopFrames: loop,
              placeFrames: head,
            ),
          ],
        ),
      );
      seed(
        const LooperState(
          status: EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          transport: TransportState(
            tempoBpm: 120,
            tempoSource: TempoSource.manual,
            masterLengthFrames: loop,
            loopBars: 4,
          ),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: loop),
            Track(channel: 1, state: TrackState.recording, lengthFrames: head),
            Track(channel: 2),
            Track(channel: 3),
          ],
        ),
      );
      control.selectTrack(1);
      await appearance.choose(appearance.state.copyWith(trackView: view));
      await pump(tester);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/tracks_take_over_loop_${view.name}.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // #1524: the longest counts the stage prints, in Spanish, on every view,
  // and the view menu open over them. Every count and unit shows in full.
  for (final view in TrackView.values) {
    testWidgets('long counts in Spanish, ${view.name} view', (tester) async {
      Track track(int channel) => Track(
        channel: channel,
        state: TrackState.playing,
        lengthFrames: 1000 * (channel == 3 ? 7 : 128),
        peelDepth: 11,
        reversed: channel == 1,
        muted: channel == 2,
      );
      seed(
        LooperState(
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          transport: const TransportState(
            masterLengthFrames: 1000,
            loopBars: 1,
          ),
          tracks: [
            for (var channel = 0; channel < 4; channel++) track(channel),
          ],
        ),
      );
      await appearance.choose(appearance.state.copyWith(trackView: view));
      await pump(tester, locale: const Locale('es'));
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/tracks_long_counts_es_${view.name}.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // The keyboard shortcuts sheet, opened over the stage as the
  // `?` key opens it: its title, group headings and key chips are bold
  // (#1526). The context comes from the menu button, since TracksView sits
  // above the theme.
  testWidgets('keyboard shortcuts sheet', (tester) async {
    seed(
      const LooperState(
        status: EngineStatus(
          isConnected: true,
          devicePresent: true,
          deviceName: 'Segno',
          sampleRate: 48000,
          inputChannels: 2,
          outputChannels: 2,
        ),
      ),
    );
    await pump(tester);
    unawaited(
      showShortcutsHelp(
        tester.element(find.byKey(const Key('stage_menu_button'))),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/tracks_shortcuts_sheet.png'),
    );
  }, skip: !rendersScreenshots);

  // #692: the FX-mode stage transform — the whole stage takes the FX purple,
  // meters recede to 40%, and each tile re-dresses with a power pill and its
  // chain's entries (or NO CHAIN). Same seed as the nominal decal, in FX mode
  // and with two real chains, so the decal shows the transform end to end.

  // The notice system (#1562): every state the top bar, a track's card and
  // the foot views take, on the console's own stage at 1920 x 1080.
  group('notices', () {
    Future<void> stage(
      WidgetTester tester, {
      TrackView view = TrackView.meters,
      bool animations = false,
      bool largeText = false,
      Locale? locale,
      Track boom = const Track(
        channel: 1,
        state: TrackState.playing,
        lengthFrames: 96000,
      ),
    }) async {
      const names = ['GUITAR', 'BOOM', 'RC-20', 'VOX'];
      for (var i = 0; i < names.length; i++) {
        await tracks.rename(i, names[i]);
      }
      await appearance.choose(appearance.state.copyWith(trackView: view));
      levels(
        const MeterLevels(
          tracks: [
            TrackLevels(peak: 0.9),
            TrackLevels(peak: 0.68),
            TrackLevels(peak: 0.55),
          ],
        ),
      );
      seed(
        LooperState(
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          tracks: [
            const Track(state: TrackState.playing, lengthFrames: 96000),
            boom,
            const Track(
              channel: 2,
              state: TrackState.playing,
              lengthFrames: 96000,
            ),
            const Track(channel: 3),
          ],
        ),
      );
      await pump(
        tester,
        animations: animations,
        locale: locale,
        largeText: largeText,
      );
    }

    Future<void> shoot(WidgetTester tester, String name) async {
      // One pump delivers the cubit's state, the next draws it; reduced
      // motion still fades a message in, over 160 ms (SEG-230).
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(TracksView),
        matchesGoldenFile('goldens/notice_$name.png'),
      );
      // Let the message run out, so no timer outlives the scene.
      await tester.pump(const Duration(seconds: 10));
    }

    // SEG-302: the interface on the USB port the touch screens share, while
    // the tracks play.
    group('shared USB port', () {
      setUpAll(loadBundledFonts);

      for (final locale in AppLocalizations.supportedLocales) {
        for (final (device, large) in [
          ('Scarlett 4i4 USB', false),
          ('Scarlett 4i4 USB', true),
          // The longest of the family.
          ('Scarlett 18i20 USB', false),
          ('Scarlett 18i20 USB', true),
        ]) {
          final name =
              'shared_port_${locale.languageCode}'
              '${large ? '_large' : ''}';
          testWidgets('$name, $device', (tester) async {
            await stage(tester, locale: locale, largeText: large);
            notices.raise(
              Notice(
                id: AppNoticeId.sharedPort,
                tone: NoticeTone.warning,
                title: (l10n) => l10n.sharedPortTitle(device),
                body: (l10n) => l10n.sharedPortBody,
                secondary: NoticeAction(
                  id: AppNoticeId.sharedPortDismiss,
                  label: (l10n) => l10n.dismiss,
                  closes: true,
                  onPressed: () {},
                ),
              ),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 200));
            final words = tester.renderObject<RenderParagraph>(
              find.descendant(
                of: find.byKey(const Key('notice_sentence_wrapped')),
                matching: find.byType(RichText),
              ),
            );
            final l10n = lookupAppLocalizations(locale);
            expect(words.didExceedMaxLines, isFalse);
            expect(
              // Each on its own line, or flowing over the two.
              words.text.toPlainText().split(RegExp(r'\n|  ')),
              [l10n.sharedPortTitle(device), l10n.sharedPortBody],
            );
            expect(find.byKey(const Key('sharedPort_dismiss')), findsOneWidget);
            if (rendersScreenshots && device == 'Scarlett 4i4 USB') {
              await shoot(tester, name);
            }
          });
        }
      }
    });

    // Titles still cut at 1920: none since the Lock button became an icon
    // (SEG-230). One that is cut goes here and fails once it fits.
    const stillCut = <String, Set<String>>{'en': {}, 'es': {}};

    // Every message the band says, in each language, on the stage at
    // 1920: centred on the band, on one line or two, it is never cut and
    // its button shows (owner, SEG-230).
    // Measured in the faces the app bundles whether or not the scenes
    // render: the test font's wide squares would cut every message.
    group('fit', () {
      setUpAll(loadBundledFonts);

      for (final locale in AppLocalizations.supportedLocales) {
        testWidgets('every band message fits the band whole '
            '(${locale.languageCode})', (tester) async {
          await stage(tester, locale: locale);
          final l10n = lookupAppLocalizations(locale);
          final cut = <String>[];
          for (final (index, copy) in noticeCopies.indexed) {
            final notice = Notice(
              id: 'copy_$index',
              tone: copy.tone,
              title: copy.title,
              body: copy.body,
              action: copy.action == null
                  ? null
                  : NoticeAction(label: copy.action!, onPressed: () {}),
              secondary: copy.secondary == null
                  ? null
                  : NoticeAction(label: copy.secondary!, onPressed: () {}),
            );
            if (copy.tone == NoticeTone.critical) {
              notices.raise(notice);
            } else {
              notices.show(notice);
            }
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 200));
            final row = find.byKey(Key('notice_bar_copy_$index'));
            // One line, or two when one does not hold it: neither is cut.
            final wrapped = find.descendant(
              of: row,
              matching: find.byKey(const Key('notice_sentence_wrapped')),
            );
            final title = tester.renderObject<RenderParagraph>(
              find.descendant(
                of: wrapped.evaluate().isNotEmpty
                    ? wrapped
                    : find.descendant(
                        of: row,
                        matching: find.byKey(
                          const Key('notice_sentence_title'),
                        ),
                      ),
                matching: find.byType(RichText),
              ),
            );
            final problems = [
              if (title.didExceedMaxLines) 'title cut',
              if (copy.action != null &&
                  find
                      .descendant(
                        of: row,
                        matching: find.text(copy.action!(l10n)),
                      )
                      .evaluate()
                      .isEmpty)
                'button left out',
            ];
            final known = stillCut[locale.languageCode]!.any(
              (entry) =>
                  entry == copy.title(l10n) ||
                  entry == '${copy.name}: ${copy.title(l10n)}',
            );
            if (problems.isNotEmpty && !known) {
              cut.add(
                '${copy.name}: "${copy.title(l10n)}" ${problems.join(', ')}',
              );
            } else if (problems.isEmpty && known) {
              cut.add('${copy.name}: "${copy.title(l10n)}" fits now');
            }
            notices.clear(notice.id);
            await tester.pump(const Duration(milliseconds: 200));
          }
          await tester.pump(const Duration(seconds: 10));
          expect(cut, isEmpty, reason: cut.join('\n'));
        });
      }
    });

    // SEG-274: the time line is on the band's bottom edge, clear of the
    // words, for one line and two, in each language and text size.
    group('time line', () {
      setUpAll(loadBundledFonts);

      for (final locale in AppLocalizations.supportedLocales) {
        for (final large in [false, true]) {
          testWidgets("the time line is on the band's edge, clear of the "
              'words (${locale.languageCode}${large ? ', large' : ''})', (
            tester,
          ) async {
            await stage(tester, locale: locale, largeText: large);
            final band = tester.getRect(find.byKey(const Key('stage_top_bar')));
            for (final (lines, title) in [
              (1, 'Saved Evening loop'),
              (2, 'Could not save your current session. ' * 2),
            ]) {
              notices.show(Notice(id: 'said', title: (_) => title.trim()));
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 200));
              expect(
                find.byKey(const Key('notice_sentence_wrapped')),
                lines == 2 ? findsOneWidget : findsNothing,
              );
              final words = tester.getRect(
                find.byKey(const Key('notice_bar_text')),
              );
              final line = tester.getRect(
                find.byKey(const Key('notice_bar_time_left')),
              );
              expect(line.bottom, band.bottom, reason: title);
              expect(
                line.top - words.bottom,
                greaterThanOrEqualTo(16),
                reason: title,
              );
              notices.clear('said');
              await tester.pump(const Duration(milliseconds: 200));
            }
            await tester.pump(const Duration(seconds: 10));
          });
        }
      }

      testWidgets('once a message has faded in, the time line runs from its '
          'left edge to its right, and its parts share one centre '
          '(SEG-281)', (tester) async {
        await stage(tester);
        for (final (shape, title, button) in [
          ('one line', 'Saved Evening loop', null),
          ('with a button', 'Cleared all tracks', 'Undo'),
          ('two lines', 'Could not save your current session. ' * 2, null),
          (
            'two lines and a button',
            'Could not save the session. ' * 3,
            'Undo',
          ),
        ]) {
          notices.show(
            Notice(
              id: 'said',
              tone: NoticeTone.warning,
              title: (_) => title.trim(),
              action: button == null
                  ? null
                  : NoticeAction(
                      id: 'said_action',
                      label: (_) => button,
                      onPressed: () {},
                    ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          Rect rect(String key) => tester.getRect(find.byKey(Key(key)));
          expect(
            find.byKey(const Key('notice_sentence_wrapped')),
            shape.startsWith('two') ? findsOneWidget : findsNothing,
            reason: shape,
          );
          final mark = rect('notice_glyph');
          final words = rect('notice_bar_text');
          final last = button == null ? words : rect('said_action');
          final line = rect('notice_bar_time_left');
          expect(line.left, moreOrLessEquals(mark.left), reason: shape);
          expect(line.right, moreOrLessEquals(last.right), reason: shape);
          for (final part in [mark, last]) {
            expect(
              part.center.dy,
              moreOrLessEquals(words.center.dy, epsilon: 0.5),
              reason: shape,
            );
          }
          notices.clear('said');
          await tester.pump(const Duration(milliseconds: 200));
        }
        await tester.pump(const Duration(seconds: 10));
      });
    });

    // The app's own words, as `StandingNotices` raises them.
    Notice lost() => Notice(
      id: 'lost',
      tone: NoticeTone.critical,
      title: (l10n) => l10n.deviceLostNamedBanner('Scarlett 4i4'),
      action: NoticeAction(
        label: (l10n) => l10n.deviceLostBannerAction,
        onPressed: () {},
      ),
    );

    testWidgets('confirmation in the top bar', (tester) async {
      await stage(tester);
      notices.show(
        Notice(
          id: 'saved',
          tone: NoticeTone.success,
          title: (l10n) => l10n.sessionSavedAs('Night set'),
        ),
      );
      await shoot(tester, 'confirm');
    }, skip: !rendersScreenshots);

    // SEG-274: a message too long for one line, clear of its time line.
    for (final locale in AppLocalizations.supportedLocales) {
      testWidgets('two lines over the time line (${locale.languageCode})', (
        tester,
      ) async {
        await stage(tester, locale: locale, largeText: true);
        notices.show(
          Notice(
            id: 'saveFailed',
            tone: NoticeTone.warning,
            title: (l10n) => l10n.librarySaveFailed,
          ),
        );
        await shoot(tester, 'two_lines_${locale.languageCode}');
      }, skip: !rendersScreenshots);
    }

    // SEG-116: what a CTRL-jack pedal or a MIDI control did, said by the
    // app's own presenter, as the Penpot frame "External pedal
    // confirmation" draws it.
    Future<void> confirm(WidgetTester tester, ExternalFeedback feedback) async {
      final events = StreamController<ExternalFeedback>();
      final presenter = ExternalFeedbackNotices(
        feedback: events.stream,
        notices: notices,
        trackNames: () => tracks.state.names,
        rig: () => control.state.rig,
        fadeUnit: () => FadeUnit.loops,
      );
      addTearDown(() async {
        await presenter.close();
        await events.close();
      });
      events.add(feedback);
      await tester.pump();
    }

    testWidgets('an external pedal press in the top bar', (tester) async {
      await stage(tester);
      await confirm(
        tester,
        ExternalFeedback(
          actions: const [
            ExternalActionResult(
              TrackOperationAction(
                operation: TrackOperation.mute,
                scope: SelectedTrackScope(),
              ),
              [1],
            ),
          ],
        ),
      );
      await shoot(tester, 'external_press');
    }, skip: !rendersScreenshots);

    testWidgets('an expression pedal value in the top bar', (tester) async {
      await stage(tester);
      await confirm(
        tester,
        ExternalFeedback(
          values: {const TrackVolumeTarget(1): mixerTravelFor(0.5)},
        ),
      );
      await shoot(tester, 'external_value');
    }, skip: !rendersScreenshots);

    testWidgets('a multi-target pedal event in the bottom card', (
      tester,
    ) async {
      await stage(tester);
      await confirm(
        tester,
        ExternalFeedback(
          actions: const [
            ExternalActionResult(CommandAction(ControlCommand.newLoop), []),
          ],
          powers: {const FxChainTarget(FxAddress(stage: FxStage.track)): true},
          values: {
            const TrackVolumeTarget(0): mixerTravelFor(0.5),
            const TrackPanTarget(0): 0.25,
            const TrackPanTarget(1): 0.75,
          },
        ),
      );
      await shoot(tester, 'external_multi_target');
    }, skip: !rendersScreenshots);

    testWidgets('undo in the top bar', (tester) async {
      await stage(tester);
      notices.show(
        Notice(
          id: 'undo',
          title: (l10n) => l10n.undoClearAllToast,
          action: NoticeAction(
            icon: NoticeIcon.undo,
            label: (l10n) => l10n.undoClearAllAction,
            onPressed: () {},
          ),
        ),
      );
      await shoot(tester, 'undo');
    }, skip: !rendersScreenshots);

    testWidgets('a Clear all while a session opens (SEG-294)', (tester) async {
      await stage(tester);
      fxPersistence.reserveSessionLoad();
      control.clearAll();
      await shoot(tester, 'clear_all_session_opening');
    }, skip: !rendersScreenshots);

    testWidgets('an update ready to install (SEG-180)', (tester) async {
      await stage(tester);
      notices.show(
        Notice(
          id: 'updateReady',
          icon: NoticeIcon.download,
          title: (l10n) => l10n.updateReadyTitle('0.1.1'),
          action: NoticeAction(
            label: (l10n) => l10n.updateReadyOpen,
            onPressed: () {},
          ),
          secondary: NoticeAction(
            label: (l10n) => l10n.updatesPageDismiss,
            onPressed: () {},
          ),
        ),
      );
      await shoot(tester, 'update_ready');
    }, skip: !rendersScreenshots);

    testWidgets('a USB update that failed (SEG-253)', (tester) async {
      await stage(tester);
      notices.show(
        Notice(
          id: 'usbUpdateFailed',
          tone: NoticeTone.warning,
          icon: NoticeIcon.usb,
          title: (l10n) => l10n.usbUpdateFailedTitle,
          action: NoticeAction(
            label: (l10n) => l10n.setupInstallFromUsb,
            onPressed: () {},
          ),
        ),
      );
      await shoot(tester, 'usb_update_failed');
    }, skip: !rendersScreenshots);

    testWidgets('a Save that dropped the audio, with Undo', (tester) async {
      await stage(tester);
      notices.show(
        sessionOutcomeNotice(
          const SessionState(
            status: SessionStatus.success,
            outcome: SessionOutcome.saved,
            droppedAudio: DroppedAudio.undoable,
          ),
          undoDroppedAudio: () {},
        )!,
      );
      await shoot(tester, 'saved_without_audio');
    }, skip: !rendersScreenshots);

    for (final locale in const ['en', 'es']) {
      for (final low in const [false, true]) {
        testWidgets('a failed save, Internal nearly full: $low ($locale)', (
          tester,
        ) async {
          await stage(tester, locale: Locale(locale));
          notices.show(
            sessionOutcomeNotice(
              const SessionState(
                status: SessionStatus.failure,
                error: SessionError.saveFailed,
              ),
              lowInternalSpace: low,
            )!,
          );
          if (low) {
            // No time passes before the shot, so its line is still full.
            await tester.pump();
            await tester.pump();
            expect(
              find.byKey(const Key('notice_sentence_wrapped')),
              findsNothing,
            );
          }
          await shoot(tester, 'save_failed${low ? '_low_space' : ''}_$locale');
        }, skip: !rendersScreenshots);
      }
    }

    testWidgets('the outgoing changes saved apart', (tester) async {
      await stage(tester);
      notices.show(
        sessionKeptApartNotice(
          const SessionState(
            status: SessionStatus.success,
            outcome: SessionOutcome.loaded,
            savedApart: (session: 'Evening loop', changes: 'New session 5'),
          ),
        )!,
      );
      await shoot(tester, 'session_kept_apart');
    }, skip: !rendersScreenshots);

    testWidgets('warning in the top bar', (tester) async {
      await stage(tester);
      notices.show(
        Notice(
          id: 'midi',
          tone: NoticeTone.warning,
          title: (l10n) => l10n.midiLostToastTitle,
          body: (l10n) => l10n.midiLostToastBody,
        ),
      );
      await shoot(tester, 'warning');
    }, skip: !rendersScreenshots);

    for (final (name, outputs, locale) in [
      ('one_output', [0], null),
      ('two_outputs', [0, 1], null),
      ('two_outputs_unnamed', [1, 2], null),
      ('one_output_es', [0], const Locale('es')),
      ('two_outputs_es', [0, 1], const Locale('es')),
      ('two_outputs_unnamed_es', [1, 2], const Locale('es')),
      ('three_outputs_es', [0, 1, 2], const Locale('es')),
    ]) {
      testWidgets('a damaged signal: $name', (tester) async {
        await stage(tester, locale: locale);
        notices.show(
          outputFaultNotice(outputs, names: const {0: 'Main'}, channels: 8),
        );
        // No time passes before the shot, so its time line is still full.
        await tester.pump();
        await tester.pump();
        // One line, with its button.
        expect(find.byKey(const Key('notice_sentence_wrapped')), findsNothing);
        expect(find.text(locale == null ? 'Sound' : 'Sonido'), findsOneWidget);
        await shoot(tester, 'output_fault_$name');
      }, skip: !rendersScreenshots);
    }

    testWidgets('critical must-act: the whole bar', (tester) async {
      await stage(tester);
      notices.raise(lost());
      await shoot(tester, 'must_act_critical');
    }, skip: !rendersScreenshots);

    // SEG-194: a running count-in takes the centre from a standing
    // must-act message for its beats; the bar keeps the message's tint.
    testWidgets('a count-in over a critical must-act', (tester) async {
      seed(
        const LooperState(
          status: EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Segno',
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          transport: TransportState(
            tempoBpm: 84,
            tempoSource: TempoSource.manual,
            countingIn: true,
            countInBeatsLeft: 4,
          ),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 96000),
            Track(channel: 1),
            Track(channel: 2),
            Track(channel: 3),
          ],
        ),
      );
      await pump(tester);
      notices.raise(lost());
      await shoot(tester, 'must_act_count_in');
    }, skip: !rendersScreenshots);

    for (final locale in [null, const Locale('es')]) {
      final tag = locale == null ? '' : '_es';
      testWidgets('effects held off: a warning until it is closed$tag', (
        tester,
      ) async {
        await stage(tester, locale: locale);
        notices.raise(
          Notice(
            id: 'fx_held',
            tone: NoticeTone.warning,
            title: (l10n) => l10n.fxHeldTitle,
            body: (l10n) => l10n.fxHeldTake('RC-20', 'Acoustic guitar'),
            shortBody: (_) => 'RC-20',
            action: NoticeAction(
              label: (l10n) => l10n.fxHeldOpen,
              onPressed: () {},
            ),
            secondary: NoticeAction(
              label: (l10n) => l10n.dismiss,
              closes: true,
              onPressed: () {},
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(const Key('notice_sentence_wrapped')), findsNothing);
        await shoot(tester, 'must_act_warning$tag');
      }, skip: !rendersScreenshots);
    }

    for (final locale in AppLocalizations.supportedLocales) {
      for (final (name, title, open) in <(String, NoticeText, NoticeText)>[
        ('one', (l) => l.missingInput(5), (l) => l.missingPortsOpen),
        ('outputs', (l) => l.missingOutputs(3, 4), (l) => l.missingPortsOpen),
        ('more', (l) => l.missingPorts(2), (l) => l.missingPortsOpen),
        (
          'backing',
          (l) => l.missingOutputs(3, 4),
          (l) => l.missingPortsOpenBacking,
        ),
      ]) {
        testWidgets('ports the interface lacks: $name '
            '(${locale.languageCode})', (tester) async {
          await stage(tester, locale: locale);
          notices.raise(
            Notice(
              id: 'missing_ports',
              tone: NoticeTone.warning,
              title: title,
              action: NoticeAction(label: open, onPressed: () {}),
              secondary: NoticeAction(
                label: (l10n) => l10n.dismiss,
                closes: true,
                onPressed: () {},
              ),
            ),
          );
          await shoot(tester, 'missing_${name}_${locale.languageCode}');
        }, skip: !rendersScreenshots);
      }
    }

    // SEG-102: the supply's voltage is too low, on the stage and in a foot
    // mode.
    for (final locale in AppLocalizations.supportedLocales) {
      for (final large in [false, true]) {
        for (final foot in [false, true]) {
          final tag =
              '${foot ? '_foot' : ''}_${locale.languageCode}'
              '${large ? '_large' : ''}';
          testWidgets('a power supply too weak: low_power$tag', (tester) async {
            if (foot) control.setMode(InteractionMode.reverse);
            await stage(tester, locale: locale, largeText: large);
            notices.raise(lowPowerNotice(onDismiss: () {}));
            await shoot(tester, 'low_power$tag');
          }, skip: !rendersScreenshots);
        }
      }
    }

    for (final view in TrackView.values) {
      testWidgets("a track's message on its card, ${view.name} view", (
        tester,
      ) async {
        await stage(tester, view: view);
        notices.showOnTrack(
          1,
          Notice(
            id: 'rec',
            tone: NoticeTone.warning,
            overline: (l10n) => l10n.noticeRecRefused,
            title: (l10n) => l10n.recordRefusedTitle,
            body: (l10n) => l10n.recordRefusedBody,
          ),
        );
        await shoot(tester, 'track_${view.name}');
      }, skip: !rendersScreenshots);
    }

    // The longest message under a ring: its words fill the room, with no mark.
    testWidgets('the longest message under a ring', (tester) async {
      const locale = Locale('es');
      await stage(tester, view: TrackView.rings, locale: locale);
      notices.showOnTrack(
        1,
        Notice(
          id: 'fx',
          tone: NoticeTone.warning,
          overline: (l10n) => l10n.noticeEffectsRecorded,
          title: (l10n) => l10n.fxTakePrintedTitle,
          body: (l10n) => l10n.fxTakePrintedBody,
        ),
      );
      await shoot(tester, 'track_rings_long_es');
    }, skip: !rendersScreenshots);

    // The NoticeDetect boards (SEG-226): a trimmed first loop said on its
    // column, on its column with nothing for Undo while the take runs on into
    // an overdub, in the band from the other bank, and under its ring.
    for (final (name, undo, bank, view) in [
      ('detect', true, 0, TrackView.meters),
      ('detect_dub', false, 0, TrackView.meters),
      ('detect_band', true, 1, TrackView.meters),
      ('detect_rings', true, 0, TrackView.rings),
    ]) {
      for (final locale in const [Locale('en'), Locale('es')]) {
        final suffix = locale.languageCode == 'en' ? '' : '_es';
        testWidgets('a trimmed first loop, $name $locale', (tester) async {
          await stage(tester, view: view, locale: locale);
          for (var i = 1; i < 4; i++) {
            await tracks.rename(i, 'TRACK ${i + 1}');
          }
          seed(
            LooperState(
              status: const EngineStatus(
                isConnected: true,
                devicePresent: true,
                deviceName: 'Segno',
                sampleRate: 48000,
                inputChannels: 2,
                outputChannels: 2,
              ),
              transport: const TransportState(
                deviceRunning: true,
                tempoBpm: 84,
                tempoSource: TempoSource.derived,
                loopBeats: 16,
                masterLengthFrames: 548571,
              ),
              tracks: [
                Track(
                  state: undo ? TrackState.playing : TrackState.overdubbing,
                  lengthFrames: 548571,
                ),
                for (var channel = 1; channel < 8; channel++)
                  Track(channel: channel),
              ],
            ),
          );
          await tester.pumpWidget(const SizedBox.shrink());
          await pump(tester, locale: locale);
          if (bank == 1) control.browseBank(1);
          await tester.pumpAndSettle();
          notices.showOnTrack(0, autoLoopDetectedNotice(undoKeepsPress: undo));
          await shoot(tester, '$name$suffix');
        }, skip: !rendersScreenshots);
      }
    }

    // SEG-225: a file's load into BOOM ended after the Library closed
    // (`NoticeLoaded`, `NoticeLoadFailed`).
    for (final locale in AppLocalizations.supportedLocales) {
      for (final view in TrackView.values) {
        for (final (name, boom, notice) in [
          (
            'loaded',
            const Track(
              channel: 1,
              state: TrackState.stopped,
              lengthFrames: 96000,
            ),
            UseInLoopNotices.loaded,
          ),
          (
            'failed',
            const Track(channel: 1),
            UseInLoopNotices.failed(trackTaken: false),
          ),
          (
            'taken',
            const Track(
              channel: 1,
              state: TrackState.stopped,
              lengthFrames: 96000,
            ),
            UseInLoopNotices.failed(trackTaken: true),
          ),
        ]) {
          final file =
              'use_in_loop_${name}_${view.name}_${locale.languageCode}';
          testWidgets(file, (tester) async {
            await stage(tester, view: view, locale: locale, boom: boom);
            notices.showOnTrack(1, notice);
            await shoot(tester, file);
          }, skip: !rendersScreenshots);
        }
      }
    }

    // SEG-300: the loops fill the memory.
    for (final locale in const [Locale('en'), Locale('es')]) {
      testWidgets('Record with the memory full, ${locale.languageCode}', (
        tester,
      ) async {
        await stage(tester, locale: locale);
        notices.showOnTrack(
          1,
          Notice(
            id: 'memory',
            tone: NoticeTone.warning,
            overline: (l10n) => l10n.noticeRecRefused,
            title: (l10n) => l10n.recordRefusedTitle,
            body: (l10n) => l10n.recordMemoryFullBody,
          ),
        );
        await shoot(tester, 'memory_full_${locale.languageCode}');
      }, skip: !rendersScreenshots);
    }

    // SEG-230: `System / Backing up`, the share copied as a growing line.
    Notice backup(double progress) => Notice(
      id: 'backup',
      icon: NoticeIcon.usb,
      title: (l10n) => l10n.backupBandTitle('Evening loop'),
      body: (l10n) => l10n.backupBandShare((progress * 100).floor()),
      progress: progress,
    );

    testWidgets('a backup to USB in the band', (tester) async {
      await stage(tester);
      notices.raise(backup(0.62));
      await shoot(tester, 'backup');
      notices.clear('backup');
    }, skip: !rendersScreenshots);

    // SEG-230: `Audio / another interface plugged in`.
    Notice plugged() => Notice(
      id: 'audioPlugged',
      icon: NoticeIcon.plugZap,
      title: (l10n) => l10n.audioPluggedTitle('Babyface Pro'),
      action: NoticeAction(
        id: 'audioPlugged_use',
        label: (l10n) => l10n.audioPluggedUse,
        onPressed: () {},
      ),
    );

    testWidgets('another audio interface plugged in', (tester) async {
      await stage(tester);
      notices.show(plugged());
      await shoot(tester, 'audio_plugged');
    }, skip: !rendersScreenshots);

    // SEG-238: `External pedals / a pedal is plugged in`.
    testWidgets('a new pedal plugged in', (tester) async {
      await stage(tester);
      notices.show(
        Notice(
          id: 'pedalPlugged',
          icon: NoticeIcon.pedal,
          title: (l10n) => l10n.pedalPluggedTitle('CTRL 2'),
          action: NoticeAction(
            id: 'pedalPlugged_setUp',
            label: (l10n) => l10n.pedalPluggedSetUp,
            filled: true,
            onPressed: () {},
          ),
        ),
      );
      await shoot(tester, 'pedal_plugged');
    }, skip: !rendersScreenshots);

    // SEG-230: the power-supply warning, its words and Not now only (the
    // owner's power decision: the console's own button powers it off).
    testWidgets('the power-supply warning in the band', (tester) async {
      await stage(tester);
      notices.raise(
        Notice(
          id: 'powerCycle',
          tone: NoticeTone.warning,
          icon: NoticeIcon.plugZap,
          title: (l10n) => l10n.powerCycleBannerTitle,
          action: NoticeAction(
            id: 'powerCycle_dismiss',
            label: (l10n) => l10n.powerCycleBannerDismiss,
            onPressed: () {},
          ),
        ),
      );
      await shoot(tester, 'power_cycle');
      notices.clear('powerCycle');
    }, skip: !rendersScreenshots);

    // SEG-230: the notices' motion at 60 frames a second, for the review
    // video: a passing message coming and giving way to another (the old
    // one fades out, then the new one fades in), a brief confirmation's
    // values on the columns, a track's message and ring, the critical tint,
    // and a backup's line growing.
    testWidgets('the notices, frame by frame', (tester) async {
      await stage(tester, animations: true);
      var index = 0;
      const tick = Duration(microseconds: 16667);
      Future<void> run(int frames) async {
        for (var i = 0; i < frames; i++) {
          await tester.pump(tick);
          await expectLater(
            find.byType(MaterialApp),
            matchesGoldenFile(
              'goldens/anim_notices/'
              'frame_${(index++).toString().padLeft(4, '0')}.png',
            ),
          );
        }
      }

      await run(12);
      notices.show(
        Notice(
          id: 'cleared',
          tone: NoticeTone.success,
          title: (l10n) => l10n.sessionSavedAs('Night set'),
        ),
      );
      await run(45);
      notices.show(plugged());
      await run(70);
      notices.clear('audioPlugged');
      await run(30);
      // A pedal press: each value on its own column.
      notices.show(
        Notice(
          id: 'pedal',
          tone: NoticeTone.success,
          brief: true,
          title: (_) => '2 targets changed',
          detailRows: [
            NoticeDetailRow(
              label: (_) => 'GUITAR · Volume',
              value: (_) => '−6.0 dB',
              channel: 0,
              short: (_) => 'Volume',
            ),
            NoticeDetailRow(
              label: (_) => 'BOOM · Volume',
              value: (_) => '−3.0 dB',
              channel: 1,
              short: (_) => 'Volume',
            ),
          ],
        ),
      );
      await run(70);
      notices.clear('pedal');
      await run(30);
      // A track's own message, ringed.
      notices.showOnTrack(
        1,
        Notice(
          id: 'rec',
          tone: NoticeTone.warning,
          overline: (l10n) => l10n.noticeRecRefused,
          title: (l10n) => l10n.recordRefusedTitle,
          body: (l10n) => l10n.recordRefusedBody,
        ),
      );
      await run(70);
      notices.clear('rec');
      await run(30);
      // The critical tint coming and going.
      notices.raise(lost());
      await run(60);
      notices.clear('lost');
      await run(30);
      // A backup's line growing as it copies.
      for (final share in const [0.1, 0.35, 0.6, 0.85, 1.0]) {
        notices.raise(backup(share));
        await run(14);
      }
      notices.clear('backup');
      await run(30);
    }, skip: !rendersScreenshots);

    testWidgets('must-act on a performance view (Mixer)', (tester) async {
      when(repository.allMonitors).thenReturn(const {});
      control.setMode(InteractionMode.mixer);
      await stage(tester);
      notices.raise(lost());
      await shoot(tester, 'foot_must_act');
    }, skip: !rendersScreenshots);
  });

  // SEG-233: the edit panel over the stage (PanelFx, PanelMix, FxInput,
  // FxOptions, FxMove) and the add sheet (FxAddRack, FxAddSingle).
  group('edit panel', () {
    const status = EngineStatus(
      isConnected: true,
      devicePresent: true,
      deviceName: 'Segno',
      sampleRate: 48000,
      inputChannels: 2,
      outputChannels: 4,
    );
    final chain = [
      BuiltInEffect(type: TrackEffectType.delay, slotId: 'd1'),
      BuiltInEffect(type: TrackEffectType.reverb, slotId: 'r1'),
      BuiltInEffect(type: TrackEffectType.filter, slotId: 'f1', enabled: false),
      BuiltInEffect(
        type: TrackEffectType.tremolo,
        slotId: 't1',
        enabled: false,
      ),
    ];

    LooperState rig({
      List<TrackEffect> effects = const [],
      bool chainOn = true,
      List<Lane> lanes = const [],
      Set<FxAddress> held = const {},
      int inputs = 2,
    }) => LooperState(
      status: EngineStatus(
        isConnected: status.isConnected,
        devicePresent: status.devicePresent,
        deviceName: status.deviceName,
        sampleRate: status.sampleRate,
        inputChannels: inputs,
        outputChannels: status.outputChannels,
      ),
      fxHeld: held,
      outputBusCount: 2,
      transport: const TransportState(
        tempoBpm: 84,
        tempoSource: TempoSource.manual,
      ),
      tracks: [
        const Track(state: TrackState.playing, lengthFrames: 96000),
        Track(
          channel: 1,
          state: TrackState.overdubbing,
          lengthFrames: 96000,
          volume: 1.4,
          outputMask: 0xF,
          effects: effects,
          chainEnabled: chainOn,
          lanes: lanes,
        ),
        const Track(channel: 2),
        const Track(channel: 3, state: TrackState.playing, muted: true),
      ],
    );

    void stubWrites() {
      registerFallbackValue(const FxAddress(stage: FxStage.track));
      when(() => repository.trackEffects(any())).thenReturn(const []);
      when(
        () => repository.setTrackEffects(
          channel: any(named: 'channel'),
          effects: any(named: 'effects'),
        ),
      ).thenReturn(EngineResult.ok);
      when(
        () => repository.setMonitorEffects(
          input: any(named: 'input'),
          effects: any(named: 'effects'),
        ),
      ).thenReturn(EngineResult.ok);
      when(
        () => repository.settleFxRecipes(
          waitForCallback: any(named: 'waitForCallback'),
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((_) async => EngineResult.ok);
      when(() => repository.monitorChainEnabled(any())).thenReturn(true);
      when(() => repository.fxRoomNs).thenReturn(1 << 40);
      when(() => repository.fxChainHeld(any())).thenReturn(false);
      when(() => repository.fxHeldChainFits(any())).thenReturn(true);
      registerFallbackValue(<FxAddress, bool>{});
      registerFallbackValue(<FxAddress, List<TrackEffect>>{});
      when(
        () => repository.fxGrowthNs(
          any(),
          chainSwitches: any(named: 'chainSwitches'),
        ),
      ).thenReturn(0);
    }

    /// Lead Crunch from the Guitar family on input 1, as FxInput draws.
    List<TrackEffect> leadCrunch() {
      final guitar = catalogue.families.firstWhere((f) => f.slug == 'guitar');
      final preset = guitar.presets.firstWhere((p) => p.name == 'Lead Crunch');
      final rack = fxFactoryRack(preset, placement: FxPlacement.pre);
      return [for (final (i, fx) in rack.indexed) fx.copyWith(slotId: 'm$i')];
    }

    Future<void> openPanel(
      WidgetTester tester,
      FxDestination destination, {
      Locale? locale,
      bool animations = false,
      bool largeText = false,
    }) async {
      await pump(
        tester,
        locale: locale,
        animations: animations,
        largeText: largeText,
      );
      stageEdits.open(destination);
      // The cubit's change reaches the stage on the next frame, and the
      // panel's motion starts there.
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> shoot(WidgetTester tester, String name) => expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/$name.png'),
    );

    // The panel's motion at 60 frames a second, for the review video: it
    // slides up (180 ms), the tabs swap, a block's options open and close,
    // a block is held, moved and let go, the add sheet opens, a rack plays
    // and is cancelled, and the panel slides away (120 ms).
    testWidgets('the edit panel, frame by frame', (tester) async {
      stubWrites();
      seed(rig(effects: chain));
      // The rig changes as the engine takes the move.
      final changes = StreamController<LooperState>();
      addTearDown(changes.close);
      whenListen(bloc, changes.stream, initialState: rig(effects: chain));
      await pump(tester, animations: true);
      var index = 0;
      const tick = Duration(microseconds: 16667);
      Future<void> frame() => expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile(
          'goldens/anim_panel/frame_${(index++).toString().padLeft(4, '0')}'
          '.png',
        ),
      );
      Future<void> run(int frames) async {
        for (var i = 0; i < frames; i++) {
          await tester.pump(tick);
          await frame();
        }
      }

      await run(10);
      stageEdits.open(const FxDestination.recordedTrack(1));
      await run(40);
      await tester.tap(
        find.byKey(const ValueKey(('edit_panel_tab', StageEditTab.mix))),
      );
      await run(30);
      await tester.tap(
        find.byKey(const ValueKey(('edit_panel_tab', StageEditTab.effects))),
      );
      await run(30);
      await tester.tap(find.byKey(const ValueKey('fx_block_d1')));
      await run(40);
      await tester.tapAt(const Offset(1600, 880));
      await run(30);
      final hold = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('fx_block_r1'))),
      );
      await run(36);
      for (var i = 0; i < 16; i++) {
        await hold.moveBy(const Offset(-18, 0));
        await run(1);
      }
      await run(20);
      await hold.up();
      changes.add(rig(effects: [chain[1], chain[0], chain[2], chain[3]]));
      await run(30);
      await tester.tap(find.byKey(const Key('fx_chain_add')));
      await run(30);
      await tester.tap(find.byKey(const ValueKey(('fx_add_family', 'guitar'))));
      await run(15);
      final guitar = catalogue.families.firstWhere((f) => f.slug == 'guitar');
      final preset = guitar.presets.firstWhere((p) => p.name == 'Lead Crunch');
      await tester.tap(
        find.byKey(ValueKey(('fx_add_sound', fxRackPresetKey(guitar, preset)))),
      );
      await run(30);
      await tester.tap(find.byKey(const Key('fx_add_cancel')));
      await run(30);
      await tester.tap(find.byKey(const Key('edit_panel_close')));
      await run(30);
    }, skip: !rendersScreenshots);

    // The old FX features' motion at 60 frames a second, for the review
    // video: a rack's menu opens and closes, a block cut by the row's edge
    // scrolls into view, the chain dims off and back, and a saved sound's
    // menu and the delete question open and close.
    testWidgets('the FX menus and the chain switch, frame by frame', (
      tester,
    ) async {
      stubWrites();
      // The whole rack and one more effect: longer than the row.
      final effects = [
        ...leadCrunch(),
        BuiltInEffect(type: TrackEffectType.delay, slotId: 'd1'),
      ];
      when(() => repository.trackEffects(any())).thenReturn(effects);
      seed(rig(effects: effects));
      final changes = StreamController<LooperState>();
      addTearDown(changes.close);
      whenListen(bloc, changes.stream, initialState: rig(effects: effects));
      await pump(tester, animations: true);
      final presets = tester
          .element(find.byType(TracksView))
          .read<FxPresetsCubit>();
      await tester.runAsync(
        () => presets.save(name: 'Warm room', entries: [effects.last]),
      );
      var index = 0;
      const tick = Duration(microseconds: 16667);
      Future<void> run(int frames) async {
        for (var i = 0; i < frames; i++) {
          await tester.pump(tick);
          await expectLater(
            find.byType(MaterialApp),
            matchesGoldenFile(
              'goldens/anim_fx_more/frame_'
              '${(index++).toString().padLeft(4, '0')}.png',
            ),
          );
        }
      }

      stageEdits.open(const FxDestination.recordedTrack(1));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await run(6);
      await tester.tap(find.text('Lead Crunch'));
      await run(14);
      await tester.tap(find.byKey(const Key('fx_rack_more')));
      await run(24);
      await tester.tapAt(const Offset(1700, 1000));
      await run(20);
      final row = tester.getRect(find.byKey(const Key('fx_chain_scroll')));
      await tester.tapAt(Offset(row.right - 40, row.bottom - 48));
      await run(24);
      changes.add(rig(effects: effects, chainOn: false));
      await run(30);
      changes.add(rig(effects: effects));
      await run(24);
      // + Add is past the row's edge on this long chain.
      stageEdits.startAdding();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const Key('fx_add_saved')));
      await run(10);
      await tester.tap(
        find.byKey(const ValueKey(('fx_sound_more', 'Warm room'))),
      );
      await run(24);
      await tester.tap(find.byKey(const Key('fx_sound_delete')));
      await run(24);
      await tester.tap(find.byKey(const Key('fx_delete_sound_cancel')));
      await run(20);
      await tester.tap(find.byKey(const Key('fx_add_cancel')));
      stageEdits.dismiss();
      await tester.pump(const Duration(milliseconds: 400));
    }, skip: !rendersScreenshots);

    for (final locale in [const Locale('en'), const Locale('es')]) {
      final tag = locale.languageCode == 'en' ? '' : '_es';
      testWidgets('the Effects tab$tag', (tester) async {
        stubWrites();
        seed(rig(effects: chain));
        await openPanel(
          tester,
          const FxDestination.recordedTrack(1),
          locale: locale,
        );
        await shoot(tester, 'edit_panel_fx$tag');
        stageEdits.dismiss();
        await tester.pump(const Duration(milliseconds: 400));
      }, skip: !rendersScreenshots);

      // SEG-153: a take whose chain the effects budget holds off.
      testWidgets('a chain held off for room$tag', (tester) async {
        stubWrites();
        await tracks.rename(1, 'RC-20');
        const take = FxAddress(stage: FxStage.loop, index: 1, lane: 1);
        when(() => repository.fxHeldChainFits(take)).thenReturn(false);
        final lanes = [
          const Lane(inputChannel: 0),
          Lane(inputChannel: 1, effects: chain),
        ];
        seed(rig(lanes: lanes, held: {take}));
        await openPanel(
          tester,
          FxDestination.recordedTrack(1, part: FxTrackPart.part(1)),
          locale: locale,
        );
        await shoot(tester, 'fx_chain_held$tag');
        stageEdits.dismiss();
        await tester.pump(const Duration(milliseconds: 400));
      }, skip: !rendersScreenshots);

      // SEG-156: each refusal names what was asked for.
      for (final (name, act) in [
        (
          'fx_no_room_add',
          (WidgetTester tester, VoidCallback fill) async {
            stageEdits.startAdding();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.byKey(const Key('fx_add_singles')));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
            fill();
            await tester.tap(
              find.byKey(const ValueKey(('fx_add_single', 'drive'))),
            );
          },
        ),
        (
          'fx_no_room_turn_on',
          (WidgetTester tester, VoidCallback fill) async {
            fill();
            await tester.tap(find.byKey(const Key('fx_chain_switch')));
          },
        ),
        (
          'fx_no_room_setting',
          (WidgetTester tester, VoidCallback fill) async {
            fill();
            for (var i = 0; i < 2; i++) {
              await tester.tap(find.byKey(const ValueKey(('edit_tile', 0))));
              await tester.pump(const Duration(milliseconds: 50));
            }
          },
        ),
      ]) {
        testWidgets('$name$tag', (tester) async {
          stubWrites();
          // A chain the player switched off: the panel does not say that
          // there is no room for it, so the band does.
          final chainOn = name != 'fx_no_room_turn_on';
          when(() => repository.trackChainEnabled(any())).thenReturn(chainOn);
          final low = BuiltInEffect(type: TrackEffectType.drive, slotId: 'd1');
          final effects = [
            low.copyWith(params: [for (final _ in low.params) 0]),
          ];
          when(() => repository.trackEffects(any())).thenReturn(effects);
          when(repository.allTrackChains).thenReturn({
            1: FxChainEnvelope(chainEnabled: chainOn, entries: effects),
          });
          seed(rig(effects: effects, chainOn: chainOn));
          await openPanel(
            tester,
            const FxDestination.recordedTrack(1),
            locale: locale,
          );
          await act(tester, () {
            // Every change grows what the chain costs.
            var cost = 1000;
            when(
              () => repository.fxGrowthNs(
                any(),
                chainSwitches: any(named: 'chainSwitches'),
              ),
            ).thenAnswer((_) => cost--);
            when(() => repository.fxRoomNs).thenReturn(0);
          });
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.byKey(const Key('notice_bar_text')), findsOneWidget);
          expect(
            find.byKey(const Key('notice_sentence_wrapped')),
            findsNothing,
          );
          await shoot(tester, '$name$tag');
          await tester.pump(const Duration(seconds: 7));
          stageEdits.dismiss();
          await tester.pump(const Duration(milliseconds: 400));
        }, skip: !rendersScreenshots);
      }

      testWidgets('a track that records two inputs$tag', (tester) async {
        stubWrites();
        seed(
          rig(
            effects: chain,
            lanes: const [Lane(inputChannel: 0), Lane(inputChannel: 1)],
          ),
        );
        await openPanel(
          tester,
          const FxDestination.recordedTrack(1),
          locale: locale,
        );
        await shoot(tester, 'edit_panel_fx_inputs$tag');
        stageEdits.dismiss();
        await tester.pump(const Duration(milliseconds: 400));
      }, skip: !rendersScreenshots);

      // SEG-192: the Fade time tile in both units; `_inputs`, with the two
      // rows of inputs that leave the tiles their least room.
      for (final (name, unit, inputs, large) in [
        ('', FadeUnit.loops, 2, false),
        ('_seconds', FadeUnit.seconds, 2, false),
        ('_inputs', FadeUnit.loops, 6, true),
      ]) {
        testWidgets('the Mix tab$name$tag', (tester) async {
          stubWrites();
          seed(rig(effects: chain, inputs: inputs));
          await tester.runAsync(() async {
            await settings.saveFadeDurations(
              FadeDurations(
                unit: unit,
                overrides: const {1: 2500},
                passOverrides: const {1: 0.25},
              ),
            );
            await fade.load();
          });
          await openPanel(
            tester,
            const FxDestination.recordedTrack(1),
            locale: locale,
            largeText: large,
          );
          await tester.tap(
            find.byKey(const ValueKey(('edit_panel_tab', StageEditTab.mix))),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await shoot(tester, 'edit_panel_mix$name$tag');
          stageEdits.dismiss();
          await tester.pump(const Duration(milliseconds: 400));
        }, skip: !rendersScreenshots);
      }

      testWidgets('an input with a rack$tag', (tester) async {
        stubWrites();
        final effects = leadCrunch();
        when(() => repository.monitorEffects(any())).thenReturn(effects);
        when(() => repository.allMonitors())
            .thenReturn({0: InputMonitor(input: 0, effects: effects)});
        seed(rig());
        await pump(tester, locale: locale);
        tester
            .element(find.byType(TracksView))
            .read<MonitorCubit>()
            .projectFromRepository();
        stageEdits.open(const FxDestination.liveInput(0));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.byKey(const ValueKey('fx_block_m1')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await shoot(tester, 'edit_panel_input$tag');
        await tester.tap(
          find.byKey(const ValueKey(('edit_panel_tab', StageEditTab.mix))),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await shoot(tester, 'edit_panel_input_mix$tag');
        final l10n = lookupAppLocalizations(locale);
        await tester.tap(find.byKey(Key('explain_${l10n.soundHearLive}')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await shoot(tester, 'edit_panel_input_mix_explain$tag');
        stageEdits.dismiss();
        await tester.pump(const Duration(milliseconds: 400));
      }, skip: !rendersScreenshots);

      testWidgets("a block's options$tag", (tester) async {
        stubWrites();
        seed(rig(effects: chain));
        await openPanel(
          tester,
          const FxDestination.recordedTrack(1),
          locale: locale,
        );
        await tester.tap(find.byKey(const ValueKey('fx_block_d1')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await shoot(tester, 'edit_panel_options$tag');
        stageEdits.dismiss();
        await tester.pump(const Duration(milliseconds: 400));
      }, skip: !rendersScreenshots);

      testWidgets('moving a block$tag', (tester) async {
        stubWrites();
        seed(rig(effects: chain));
        await openPanel(
          tester,
          const FxDestination.recordedTrack(1),
          locale: locale,
        );
        final reverb = tester.getCenter(
          find.byKey(const ValueKey('fx_block_r1')),
        );
        final hold = await tester.startGesture(reverb);
        await tester.pump(const Duration(milliseconds: 600));
        await hold.moveBy(const Offset(-130, 0));
        await tester.pump();
        await hold.moveBy(const Offset(-130, 0));
        await tester.pump(const Duration(milliseconds: 400));
        await shoot(tester, 'edit_panel_move$tag');
        await hold.cancel();
        stageEdits.dismiss();
        await tester.pump(const Duration(milliseconds: 400));
      }, skip: !rendersScreenshots);

      testWidgets('adding a rack$tag', (tester) async {
        stubWrites();
        seed(rig(effects: chain));
        await openPanel(
          tester,
          const FxDestination.recordedTrack(1),
          locale: locale,
        );
        await tester.tap(find.byKey(const Key('fx_chain_add')));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(
          find.byKey(const ValueKey(('fx_add_family', 'guitar'))),
        );
        await tester.pump(const Duration(milliseconds: 200));
        final guitar = catalogue.families.firstWhere((f) => f.slug == 'guitar');
        final preset = guitar.presets.firstWhere(
          (p) => p.name == 'Lead Crunch',
        );
        await tester.tap(
          find.byKey(
            ValueKey(('fx_add_sound', fxRackPresetKey(guitar, preset))),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await shoot(tester, 'fx_add_rack$tag');
        await tester.tap(find.byKey(const Key('fx_add_cancel')));
        stageEdits.dismiss();
        await tester.pump(const Duration(milliseconds: 400));
      }, skip: !rendersScreenshots);

      testWidgets('adding a single effect$tag', (tester) async {
        stubWrites();
        seed(rig(effects: chain));
        await openPanel(
          tester,
          const FxDestination.recordedTrack(1),
          locale: locale,
        );
        await tester.tap(find.byKey(const Key('fx_chain_add')));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.byKey(const Key('fx_add_singles')));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.byKey(const ValueKey(('fx_add_single', 'echo'))));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await shoot(tester, 'fx_add_single$tag');
        await tester.tap(find.byKey(const Key('fx_add_cancel')));
        stageEdits.dismiss();
        await tester.pump(const Duration(milliseconds: 400));
      }, skip: !rendersScreenshots);
    }
  });
}
