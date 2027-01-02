import 'dart:async';
import 'dart:io';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:brightness_repository/brightness_repository.dart';
import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/external_feedback_notices.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/app/view/standing_notices.dart';
import 'package:segno/appliance/appliance_host.dart';
import 'package:segno/appliance/cubit/display_brightness_cubit.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/common/edge_fade_mask.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/common/knob_pointer.dart';
import 'package:segno/common/press_dim.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/external_feedback.dart';
import 'package:segno/instruments/cubit/computer_keys_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/view/library_page.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/fx_edits.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/cubit/stage_lock_cubit.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_editor_controls.dart';
import 'package:segno/looper/model/record_timing.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/view/foot_mixer_view.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_page.dart';
import 'package:segno/looper/view/queued_blink.dart';
import 'package:segno/looper/view/reverse_mark.dart';
import 'package:segno/looper/view/stage_backing_panel.dart';
import 'package:segno/looper/view/stage_band_status.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/looper/view/stage_top_bar.dart';
import 'package:segno/looper/view/track_column.dart';
import 'package:segno/looper/view/track_meters.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/pedal/pedal.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/session/session.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/settings/settings.dart';
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno/tuner/cubit/tuner_cubit.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/test_log.dart';
import '../../helpers/text_fit.dart';
import 'foot_alignment.dart';

class _MockTempoSettings extends Mock implements TempoSettings;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockPerformanceRecorderCubit extends MockCubit<PerformanceRecorderState>
    implements PerformanceRecorderCubit;

class _MockAudioSetupCubit extends MockCubit<AudioSetupState>
    implements AudioSetupCubit;

class _MockTempoCubit extends MockCubit<TempoState> implements TempoCubit;

class _MockRecordTimingCubit extends MockCubit<RecordTimingState>
    implements RecordTimingCubit;

/// The band's start rule reads the default record timing (SEG-228).
RecordTimingCubit _recordTiming([RecordTiming timing = RecordTiming.bar]) {
  final cubit = _MockRecordTimingCubit();
  whenListen(
    cubit,
    const Stream<RecordTimingState>.empty(),
    initialState: RecordTimingState(
      defaultTiming: timing,
      recordTimingReady: true,
    ),
  );
  return cubit;
}

/// The rebuild probe for the `rebuild scope` group: a widget `TracksView.build`
/// creates unconditionally, in console and desktop layouts alike.
final Finder _chromeProbe = find.byKey(
  const Key('tracks_settings_secondaryTap'),
);

/// The rebuild probe for one track column: `_TrackSlot` builds its
/// [TrackColumn] fresh on every run, so the same instance across a pump means
/// that slot did not re-run.
Finder _column(int channel) => find.byWidgetPredicate(
  (widget) => widget is TrackColumn && widget.track.channel == channel,
);

class _MockPedalCubit extends MockCubit<PedalState> implements PedalCubit;

class _MockComputerKeys extends MockCubit<ComputerKeysState>
    implements ComputerKeysCubit;

void main() {
  late MixSettingsCoordinator mixSettings;
  late FxChainPersistence fxPersistence;
  setUpAll(() {
    registerFallbackValue(const LooperRecordPressed(0));
    registerFallbackValue(LengthEdit.doubled);
    registerFallbackValue(ClickMode.off);
  });

  late LooperBloc bloc;
  late NoticesCubit notices;
  late NoticeLog said;
  late TracksCubit tracks;
  late AppearanceCubit appearance;
  late ControlCubit control;
  late LooperRepository repository;
  late SettingsRepository settings;
  late SessionCubit session;
  late StorageCubit storage;
  late InstrumentRepository instruments;
  late MidiDeviceRepository midi;
  late PerformanceRepository performance;
  late FakeAudioEngine performanceEngine;
  // The free room an assigned Record performance sees; null is unknown.
  late PerformanceRecorderCubit performanceRecorder;
  late BackingCubit backing;
  late BackingMixCubit backingMix;
  late StreamController<MeterLevels> meterLevels;
  late AudioSetupCubit audioSetup;
  late TempoCubit tempo;
  late RecordTimingCubit recordTiming;
  late PedalRepository pedalRepo;
  late FadeSettings ownedFade;
  // The pedal link the band's Mute chip reads; none unless a test connects it.
  late PedalCubit pedalStatus;
  // The top bar's CPU readout; hidden unless a test gives it a figure.
  late FakePedalLink pedalLink;

  setUp(() {
    notices = NoticesCubit();
    said = NoticeLog(notices);
    addTearDown(() async {
      await said.close();
      await notices.close();
    });
    resetSegnoNavigatorForTest();
    // The toast registry is module-level and survives between tests; a stale
    // entry would make the next identical toast a silent duplicate. The
    // `toastification` singleton leaks too, across files, under
    // `--optimization` (#875) — reset both so this test's toasts get a live
    // overlay regardless of what ran before.
    addTearDown(() => notices.clear(AppNoticeId.undoClearAll));
    settings = SettingsRepository(store: FakeKeyValueStore());
    bloc = _MockLooperBloc();
    audioSetup = _MockAudioSetupCubit();
    whenListen(
      audioSetup,
      const Stream<AudioSetupState>.empty(),
      initialState: const AudioSetupState(),
    );
    // The footer names the count-in and click, and its tempo panel writes
    // them: one bar and Recording, both ready, unless a test seeds another.
    tempo = _MockTempoCubit();
    recordTiming = _recordTiming();
    whenListen(
      tempo,
      const Stream<TempoState>.empty(),
      initialState: const TempoState(
        countInBars: 1,
        recordStartReady: true,
        clickMode: ClickMode.rec,
        clickModeReady: true,
      ),
    );
    when(() => tempo.setTempo(any())).thenAnswer((_) async => EngineResult.ok);
    when(() => tempo.setCountInBars(any())).thenAnswer((_) async {});
    when(() => tempo.setClickMode(any())).thenAnswer((_) async {});
    tracks = TracksCubit(settings: settings);
    appearance = AppearanceCubit(settings: settings);
    repository = _MockLooperRepository();
    registerFallbackValue(<FxControlReach>[]);
    registerFallbackValue(const FxAddress(stage: FxStage.track));
    when(() => repository.fxReachFits(any())).thenReturn(true);
    when(() => repository.fxChainHeld(any())).thenReturn(false);
    when(() => repository.trackChainEnabled(any())).thenReturn(true);
    when(
      () => repository.setTrackChainEnabled(
        channel: any(named: 'channel'),
        enabled: any(named: 'enabled'),
      ),
    ).thenReturn(EngineResult.invalid);
    // Live levels reach the meters apart from the state (#1301): silence
    // unless a test sets them with [setLevels].
    meterLevels = StreamController<MeterLevels>.broadcast();
    addTearDown(meterLevels.close);
    when(() => repository.meters).thenReturn(const MeterLevels());
    when(() => repository.meterLevels).thenAnswer((_) => meterLevels.stream);
    when(() => repository.playhead).thenReturn(const Playhead());
    when(() => repository.playheads)
        .thenAnswer((_) => const Stream<Playhead>.empty());
    when(() => repository.fxReplayConfirmed).thenAnswer(
      (_) => const Stream<({int mixGeneration, int sessionRevision})>.empty(),
    );
    when(() => repository.readTrackWaveform(any())).thenReturn(Float32List(0));
    when(() => repository.clearAll(any())).thenReturn(EngineResult.ok);
    when(() => repository.undoClearAll()).thenReturn(EngineResult.ok);
    when(() => repository.state).thenReturn(const LooperState());
    when(() => repository.mixGeneration).thenReturn(0);
    when(() => repository.sessionRevision).thenReturn(0);
    when(() => repository.bounceRevision).thenReturn(0);
    when(() => repository.inputSetup).thenReturn(const InputSetup.empty());
    when(repository.allMonitors).thenReturn(const {});
    when(() => repository.laneCount(any())).thenReturn(1);
    // The FX-chain announcement reads the repository's remembered intent —
    // the same value the bloc's toggle handler negates.
    when(() => repository.trackChainEnabled(any())).thenReturn(true);
    when(() => repository.mixChanges).thenAnswer((_) => const Stream.empty());
    when(() => repository.trackPans).thenReturn(const {});
    when(() => repository.inputSetup).thenReturn(const InputSetup.empty());
    when(() => repository.monitorChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => repository.monitorParamChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => repository.looperState)
        .thenAnswer((_) => const Stream<LooperState>.empty());
    when(() => repository.rigReplaced).thenAnswer((_) => const Stream.empty());
    when(() => repository.allLaneChains()).thenReturn(const {});
    when(() => repository.allTrackChains()).thenReturn(const {});
    when(() => repository.allTracksEffects).thenReturn(const []);
    when(() => repository.outputEffects(any())).thenReturn(const []);
    when(() => repository.mixSettingsSnapshot)
        .thenReturn(MixSettingsSnapshot());
    when(() => repository.masterGain).thenReturn(1);
    when(() => repository.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    for (final stub in [
      () => repository.record(channel: any(named: 'channel')),
      () => repository.play(channel: any(named: 'channel')),
      () => repository.stopTrack(channel: any(named: 'channel')),
      () => repository.cancelArm(channel: any(named: 'channel')),
      () => repository.clear(channel: any(named: 'channel')),
    ]) {
      when(stub).thenReturn(EngineResult.ok);
    }
    when(
      () => repository.setMute(
        muted: any(named: 'muted'),
        channel: any(named: 'channel'),
      ),
    ).thenReturn(EngineResult.ok);
    // The real control cubit: it owns the system mode/cursor/bank the view
    // reads, and the M key / mode chip / number keys drive it.
    pedalLink = FakePedalLink();
    pedalRepo = PedalRepository(pedalLink);
    pedalStatus = _MockPedalCubit();
    whenListen(
      pedalStatus,
      const Stream<PedalState>.empty(),
      initialState: const PedalState(),
    );
    addTearDown(pedalRepo.dispose);
    performanceEngine = FakeAudioEngine();
    performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: performanceEngine,
      exportsRoot: () async => Directory.systemTemp.path,
    );
    fxPersistence = FxChainPersistence(looper: repository);
    mixSettings = testMixSettings(repository, settings: settings);
    addTearDown(() => unawaited(mixSettings.close()));
    ownedFade = testFadeSettings();
    final tempoSettings = _MockTempoSettings();
    when(() => tempoSettings.state).thenReturn(
      const TempoState(clickModeReady: true, recordStartReady: true),
    );
    when(() => tempoSettings.stream).thenAnswer((_) => const Stream.empty());
    control = ControlCubit(
      sessions: SessionControls(),
      log: silentLog,
      fxPersistence: fxPersistence,
      looper: repository,
      mixSettings: mixSettings,
      pedal: pedalRepo,
      settings: settings,
      performance: performance,
      fadeSettings: ownedFade,
      tempo: tempoSettings,
      ownedValues: OwnedValuePort(
        looper: repository,
        clickVolume: FakeClickVolumeControl(),
        clickMode: FakeClickModeControl(),
        recordStart: FakeRecordStartControl(),
        decay: FakeDecayControl(),
        oneShot: FakeOneShotControl(),
        recordLength: FakeRecordLengthControl(),
        recordTiming: FakeRecordTimingControl(),
        fade: ownedFade,
      ),
      tunerSettings: TunerSettings(settings: settings),
    );
    addTearDown(control.close);
    instruments = stageMenuInstruments();
    midi = stageMenuMidi();
    session = _MockSessionCubit();
    storage = mockStorageCubit();
    when(() => session.state).thenReturn(const SessionState());
    when(session.save).thenAnswer((_) async {});
    when(session.refreshSessions).thenAnswer((_) async {});
    when(() => session.saveAs(any())).thenAnswer((_) async {});
    performanceRecorder = _MockPerformanceRecorderCubit();
    backing = stageBacking();
    backingMix = stageBackingMix();
    when(() => performanceRecorder.state)
        .thenReturn(const PerformanceRecorderIdle());
    when(performanceRecorder.toggleArm)
        .thenAnswer((_) async => (accepted: true, announced: false));
  });

  /// Sets the live levels the meters read: the starting levels for a pump,
  /// and a tick for a meter already on screen.
  void setLevels(MeterLevels levels) {
    when(() => repository.meters).thenReturn(levels);
    meterLevels.add(levels);
  }

  void seedTempo(TempoState state) =>
      whenListen(tempo, const Stream<TempoState>.empty(), initialState: state);

  void seed(LooperState state) {
    when(() => bloc.state).thenReturn(state);
    // Keep the repository snapshot (what ControlIntents reads) in step with
    // the bloc state the view renders.
    when(() => repository.state).thenReturn(state);
    whenListen(bloc, const Stream<LooperState>.empty(), initialState: state);
  }

  // The post-clear-all toast renders into a toastification overlay, which
  // needs the app's Navigator above it (hence wrapping MaterialApp, not its
  // child). Inert for the tests that never raise a toast.
  //
  // [standing] puts the app's standing-notice owner above the stage, as the
  // app does.
  Future<void> pumpStage(
    WidgetTester tester, {
    KeyEventResult Function(FocusNode, KeyEvent)? onAncestorKey,
    ComputerKeysCubit? computerKeys,
    Locale? locale,
    List<NavigatorObserver> navigatorObservers = const [],
    bool standing = false,
  }) => tester.pumpWidget(
    // The app provides the pedal above the navigator, where the capture
    // dialog's route reads it.
    MultiRepositoryProvider(
      providers: [
        RepositoryProvider<InstrumentRepository>.value(value: instruments),
        RepositoryProvider<MidiDeviceRepository>.value(value: midi),

        RepositoryProvider<PedalRepository>.value(value: pedalRepo),
        RepositoryProvider(create: (_) => SavedNoticeHold()),
        RepositoryProvider<FxChainPersistence>.value(value: fxPersistence),
        RepositoryProvider(
          create: (_) => FxEdits(
            looper: repository,
            settings: settings,
            persistence: fxPersistence,
          ),
        ),
        // Not the console: Settings shows no Power.
        RepositoryProvider.value(value: const ApplianceHost(isConsole: false)),
        // The catalogue the Effects route waits for.
        BlocProvider(
          create: (_) =>
              FxCatalogueCubit(repository: TestFxCatalogue(), log: silentLog),
        ),
        BlocProvider<ControlCubit>.value(value: control),
        // The edit panel over the stage, which openFx opens.
        BlocProvider(create: (_) => StageEditCubit()),
        BlocProvider(create: (_) => FxPresetsCubit(settings: settings)),
      ],
      child: BlocProvider<NoticesCubit>.value(
        value: notices,
        child: MaterialApp(
          // The root key, so Settings and its destinations push over the stage.
          navigatorKey: segnoNavigatorKey,
          navigatorObservers: navigatorObservers,
          builder: setupHomeBuilder,
          theme: AppTheme.neon,
          locale: locale,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MultiRepositoryProvider(
            providers: [
              RepositoryProvider<InstrumentRepository>.value(
                value: instruments,
              ),
              RepositoryProvider<MidiDeviceRepository>.value(value: midi),

              RepositoryProvider<LooperRepository>.value(value: repository),
              RepositoryProvider<PerformanceRepository>.value(
                value: performance,
              ),
              RepositoryProvider<SettingsRepository>.value(value: settings),
            ],
            child: MultiBlocProvider(
              providers: [
                BlocProvider<DisplayBrightnessCubit>(
                  create: (_) => DisplayBrightnessCubit(
                    settings: settings,
                    brightness: const BrightnessRepository(),
                    outputs: const DisplayOutputsRepository(),
                  ),
                ),
                BlocProvider<LooperBloc>.value(value: bloc),
                BlocProvider<TracksCubit>.value(value: tracks),
                BlocProvider<AppearanceCubit>.value(value: appearance),
                BlocProvider<PedalCubit>.value(value: pedalStatus),
                BlocProvider<SessionCubit>.value(value: session),
                BlocProvider<StorageCubit>.value(value: storage),
                BlocProvider<BackingCubit>.value(value: backing),
                BlocProvider<BackingMixCubit>.value(value: backingMix),
                BlocProvider<PerformanceRecorderCubit>.value(
                  value: performanceRecorder,
                ),
                // The foot Tuner face reads the same cubits the app provides.
                BlocProvider<TunerCubit>(
                  create: (_) => TunerCubit(
                    repository: repository,
                    settings: TunerSettings(settings: settings),
                  ),
                ),
                BlocProvider<InputsCubit>(
                  create: (_) =>
                      InputsCubit(settings: settings, repository: repository),
                ),
                BlocProvider<OutputsCubit>(
                  create: (_) =>
                      OutputsCubit(settings: settings, repository: repository),
                ),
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
                BlocProvider<TempoCubit>.value(value: tempo),
                BlocProvider<FadeDurationsCubit>(
                  create: (_) => FadeDurationsCubit(settings: ownedFade),
                ),
                BlocProvider<RecordTimingCubit>.value(value: recordTiming),
                BlocProvider<TunerCubit>(
                  create: (_) => TunerCubit(
                    repository: repository,
                    settings: TunerSettings(settings: settings),
                  ),
                ),
              ],
              child: switch ((
                onAncestorKey,
                computerKeys,
                standing
                    ? const StandingNotices(child: TracksView())
                    : const TracksView(),
              )) {
                (null, null, final stage) => stage,
                (final onKey, final keys, final stage) => Focus(
                  onKeyEvent: onKey,
                  child: keys == null
                      ? stage
                      : BlocProvider.value(value: keys, child: stage),
                ),
              },
            ),
          ),
        ),
      ),
    ),
  );

  Future<void> pump(
    WidgetTester tester, {
    KeyEventResult Function(FocusNode, KeyEvent)? onAncestorKey,
    ComputerKeysCubit? computerKeys,
    Locale? locale,
    Size size = const Size(1920, 1080),
    List<NavigatorObserver> navigatorObservers = const [],
    bool standing = false,
  }) {
    // The appliance's 1920 x 1080 page: the Mixer's top bar holds Backing &
    // click, Reset mixer and the Tuner together, wider than the default
    // 800 px test surface.
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    return pumpStage(
      tester,
      onAncestorKey: onAncestorKey,
      computerKeys: computerKeys,
      locale: locale,
      navigatorObservers: navigatorObservers,
      standing: standing,
    );
  }

  // A clear-all on a rig with content now raises the undo toast, which mounts a
  // frame late and, once shown, holds a ~6s auto-close timer plus toast
  // animation timers. Any test that clears content must drain them or the zone
  // fails on a pending timer after teardown (the leak the first attempt hit).
  //
  // Dismissing cancels the auto-close timer, but `pumpAndSettle` stops at the
  // end of the exit animation and leaves the bare Timer `toastification`
  // schedules to retire the overlay entry still pending — enough to trip the
  // post-teardown timer check, and enough to leave the global manager's
  // overlay dead so the NEXT test's toast renders into nothing and is never
  // found. Pump a fixed span past that teardown timer instead (the same
  // global-`toastification` trap `app_test.dart` documents around its own
  // failure toast).
  Future<void> settleToasts(WidgetTester tester) async {
    await tester.pumpAndSettle(); // mount + finish the entrance animation
    notices.clear(AppNoticeId.undoClearAll); // cancels the auto-close timer
    // Past the removal animation and the overlay teardown it schedules.
    await tester.pump(const Duration(seconds: 10));
  }

  testWidgets('every tap target on the performance surface is labeled '
      '(labeledTapTargetGuideline)', (tester) async {
    // The regression net for the Big Picture's hand-labeling: any tappable
    // node added without a semantic name — an icon-only IconButton with no
    // tooltip, a bare GestureDetector, a FocusableTapTarget with no label —
    // fails this. Locks in the transport controls, track tiles, mode toggle,
    // and bank switch.
    final handle = tester.ensureSemantics();
    seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
    await pump(tester);
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });

  testWidgets('Foot Mixer replaces the track run, and Mode leaves it', (
    tester,
  ) async {
    seed(
      const LooperState(
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 48000),
          Track(channel: 1),
        ],
      ),
    );
    await pump(tester);
    control.setMode(InteractionMode.mixer);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(FootMixerView), findsOneWidget);
    expect(find.byKey(const Key('stage_track_run')), findsNothing);
    await tester.tap(find.byKey(const Key('foot_pedal_mode')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(FootMixerView), findsNothing);
    expect(find.byKey(const Key('stage_track_run')), findsOneWidget);
  });

  group("a track's message (#1562)", () {
    Notice refused() => Notice(
      id: 'rec',
      tone: NoticeTone.warning,
      title: (_) => 'Recording did not start',
    );

    Finder inBar(String text) => find.descendant(
      of: find.byKey(const Key('stage_top_bar')),
      matching: find.textContaining(text, findRichText: true),
    );

    testWidgets('a card holding a queued cue leaves it to the bar', (
      tester,
    ) async {
      seed(
        const LooperState(tracks: [Track(), Track(channel: 1, pending: true)]),
      );
      await pump(tester);
      notices.showOnTrack(1, refused());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('tracks_queued_1')), findsOneWidget);
      expect(find.byKey(const Key('track_notice_1')), findsNothing);
      expect(inBar('Recording did not start'), findsOneWidget);
      notices.clear('rec');
      // The cue blinks for as long as it waits, so nothing settles.
      await tester.pump(const Duration(milliseconds: 500));
    });

    testWidgets('a track with no card on screen is said in the bar', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
      await pump(tester);
      notices.showOnTrack(2, refused());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(inBar('Recording did not start'), findsOneWidget);
      notices.clear('rec');
      await tester.pumpAndSettle();
    });

    testWidgets('a message leaves the bars and layers line in view', (
      tester,
    ) async {
      seed(
        const LooperState(
          tracks: [
            Track(),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 96000),
          ],
        ),
      );
      await pump(tester);
      final line = tester.getRect(find.byKey(const Key('tracks_layers_1')));
      notices.showOnTrack(1, refused());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final message = find.byKey(const Key('track_notice_1'));
      expect(tester.getRect(message).top, greaterThan(line.bottom));
      expect(tester.getRect(find.byKey(const Key('tracks_layers_1'))), line);
      // Nothing that fades out with the meter holds the line.
      expect(
        find.ancestor(
          of: find.byKey(const Key('tracks_layers_1')),
          matching: find.byWidgetPredicate(
            (widget) => widget is AnimatedOpacity && widget.opacity == 0,
          ),
        ),
        findsNothing,
      );
      notices.clear('rec');
      await tester.pump(const Duration(milliseconds: 500));
    });

    testWidgets("the Track view's card says it, the bar does not", (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
      await pump(tester);
      notices.showOnTrack(1, refused());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('track_notice_1')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('stage_top_bar')),
          matching: find.textContaining(
            'Recording did not start',
            findRichText: true,
          ),
        ),
        findsNothing,
      );
      notices.clear('rec');
      await tester.pumpAndSettle();
    });
  });

  group('the menu over the stage (SEG-228)', () {
    Finder key(String name) => find.byKey(Key(name));

    Future<void> openMenu(WidgetTester tester) async {
      await tester.tap(key('stage_menu_button'));
      await tester.pump(const Duration(milliseconds: 200));
    }

    Future<String?> pushedBy(WidgetTester tester, String tile) async {
      seed(const LooperState(tracks: [Track()]));
      final pushed = <Route<dynamic>>[];
      await pump(tester, navigatorObservers: [_PushObserver(pushed.add)]);
      pushed.clear();
      await openMenu(tester);
      // No frame after the tap: the route is taken down before it builds
      // against this test's providers; its pages have their own tests.
      await tester.tap(key(tile));
      final name = pushed.isEmpty ? null : pushed.last.settings.name;
      if (pushed.isNotEmpty) {
        segnoNavigatorKey.currentState!.removeRoute(pushed.last);
      }
      await tester.pumpAndSettle();
      return name;
    }

    testWidgets('Sessions says when the open session was saved, and '
        'Instruments what plays from MIDI', (tester) async {
      final now = DateTime(2026, 12, 20, 21);
      when(() => session.state).thenReturn(
        SessionState(
          currentSessionId: 'evening',
          currentSessionName: 'Evening loop',
          sessions: [
            SessionSummary(
              id: 'evening',
              name: 'Evening loop',
              modifiedAt: now.subtract(const Duration(minutes: 2)),
            ),
          ],
        ),
      );
      instruments = stageMenuInstruments(const [
        Instrument(
          id: 'pad',
          slot: 0,
          name: 'Warm pad',
          sound: PatchSound(id: 'pad', params: [50, 50, 50]),
          midi: MidiNoteInput(enabled: true, deviceId: 'usb'),
        ),
      ]);
      midi = stageMenuMidi(
        const MidiConnection(
          devices: [MidiDevice(id: 'usb', name: 'the USB keyboard')],
        ),
      );
      seed(const LooperState(tracks: [Track()]));
      await withClock(Clock.fixed(now), () async {
        await pump(tester);
        await openMenu(tester);
      });
      expect(find.text('Evening loop · saved 2 min ago'), findsOneWidget);
      expect(find.text('Warm pad on the USB keyboard'), findsOneWidget);
    });

    testWidgets('opens over the stage and lists the five places', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      expect(key('stage_menu'), findsNothing);
      await openMenu(tester);
      expect(key('stage_menu'), findsOneWidget);
      expect(key('stage_track_run'), findsOneWidget);
      for (final tile in const [
        'stage_menu_sessions',
        'stage_menu_sound',
        'stage_menu_instruments',
        'stage_menu_setup',
        'stage_menu_record',
        'stage_menu_backing',
      ]) {
        expect(key(tile), findsOneWidget);
      }
    });

    testWidgets('Sessions opens the library', (tester) async {
      expect(
        await pushedBy(tester, 'stage_menu_sessions'),
        segnoLibraryRouteName,
      );
    });

    testWidgets('Sound opens the effects', (tester) async {
      expect(await pushedBy(tester, 'stage_menu_sound'), segnoSoundRouteName);
    });

    testWidgets('Instruments opens the Instruments page', (tester) async {
      expect(
        await pushedBy(tester, 'stage_menu_instruments'),
        segnoInstrumentsRouteName,
      );
    });

    testWidgets('Setup opens the settings', (tester) async {
      expect(
        await pushedBy(tester, 'stage_menu_setup'),
        segnoSettingsRouteName,
      );
    });

    testWidgets('Record performance arms the recorder and closes the menu', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await openMenu(tester);
      await tester.tap(key('stage_menu_record'));
      await tester.pumpAndSettle();
      verify(performanceRecorder.toggleArm).called(1);
      expect(key('stage_menu'), findsNothing);
    });

    testWidgets('while a take is saved Record performance says so and starts '
        'nothing, as the band does (SEG-232)', (tester) async {
      whenListen(
        performanceRecorder,
        const Stream<PerformanceRecorderState>.empty(),
        initialState: const PerformanceRecorderRendering(percent: 30),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await openMenu(tester);
      expect(find.text('Saving the take'), findsOneWidget);
      await tester.tap(key('stage_menu_record'));
      await tester.pump();
      verifyNever(performanceRecorder.toggleArm);
      expect(key('stage_menu'), findsOneWidget);
    });

    for (final ended in const [
      PerformanceRecorderFinalizing(endedBySessionChange: true),
      PerformanceRecorderRendering(percent: 30, endedBySessionChange: true),
    ]) {
      testWidgets('a take an Open or New session ended shows nothing on '
          'Record performance, as on the band (${ended.runtimeType}, '
          'SEG-232)', (tester) async {
        whenListen(
          performanceRecorder,
          const Stream<PerformanceRecorderState>.empty(),
          initialState: ended,
        );
        seed(const LooperState(tracks: [Track()]));
        await pump(tester);
        await openMenu(tester);
        expect(find.text('Saving the take'), findsNothing);
        expect(find.text('Record performance'), findsOneWidget);
        expect(find.byKey(const Key('stage_rec_timer')), findsNothing);
      });
    }

    testWidgets('the sheet is 820 wide, with Record performance and Backing '
        'track as two equal cards under the tiles (SEG-232)', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await openMenu(tester);
      await tester.pumpAndSettle();
      expect(tester.getSize(key('stage_menu')).width, 820);
      final record = tester.getRect(key('stage_menu_record'));
      final backing = tester.getRect(key('stage_menu_backing'));
      final setup = tester.getRect(key('stage_menu_setup'));
      expect(record.height, 96);
      expect(backing.size, record.size);
      expect(backing.left - record.right, 14);
      expect(record.top, greaterThan(setup.bottom));
      expect(backing.top, record.top);
      expect(record.width, tester.getSize(key('stage_menu_sessions')).width);
    });

    testWidgets('Backing track says where files come from with none loaded, '
        'and opens the backing panel as the menu closes (SEG-232)', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await openMenu(tester);
      expect(find.text('Add files from Library › Audio'), findsOneWidget);
      await tester.tap(key('stage_menu_backing'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(key('stage_menu'), findsNothing);
      expect(key('stage_backing_panel'), findsOneWidget);
      expect(key('stage_backing_empty'), findsOneWidget);
    });

    for (final outputs in [1, 2, 8]) {
      testWidgets('the backing panel has the outputs it plays on, of '
          '$outputs (SEG-264)', (tester) async {
        seed(
          LooperState(
            tracks: const [Track()],
            status: EngineStatus(
              isConnected: true,
              devicePresent: true,
              outputChannels: outputs * 2,
            ),
            outputBusCount: outputs,
          ),
        );
        await pump(tester);
        await openMenu(tester);
        await tester.tap(key('stage_menu_backing'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final last = key('stage_panel_output_${outputs - 1}');
        final mask = backingMix.state.mix.outputMask;
        await tester.tap(last);
        verify(() => backingMix.setOutput(mask ^ (3 << (outputs * 2 - 2))))
            .called(1);
      });
    }

    testWidgets('the backing panel takes no output before its mix is read '
        '(SEG-264)', (tester) async {
      backingMix = stageBackingMix(const BackingMixState());
      seed(
        const LooperState(
          tracks: [Track()],
          status: EngineStatus(
            isConnected: true,
            devicePresent: true,
            outputChannels: 4,
          ),
          outputBusCount: 2,
        ),
      );
      await pump(tester);
      await openMenu(tester);
      await tester.tap(key('stage_menu_backing'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(key('stage_panel_output_1'));
      verifyNever(() => backingMix.setOutput(any()));
    });

    testWidgets('Backing track names the loaded file and where it is '
        '(SEG-232)', (tester) async {
      backing = stageBacking(
        const BackingCubitState(
          backing: BackingState(
            loaded: BackingItem(digest: 'a', name: 'Intro click'),
            player: BackingPlayerState(
              transport: BackingTransport.playing,
              position: 42 * 48000,
              frames: 190 * 48000,
              sampleRate: 48000,
            ),
          ),
        ),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await openMenu(tester);
      expect(find.text('Intro click · 0:42 of 3:10'), findsOneWidget);
    });

    testWidgets('the encoder goes through the tiles, then Record, then '
        'Backing track (SEG-232)', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await openMenu(tester);
      BuildContext focused() => FocusManager.instance.primaryFocus!.context!;
      String? within() {
        String? found;
        (focused() as Element).visitAncestorElements((element) {
          final key = element.widget.key;
          if (key is ValueKey<String> && key.value.startsWith('stage_menu_')) {
            found = key.value;
            return false;
          }
          return true;
        });
        return found;
      }

      final order = <String?>[];
      for (var turn = 0; turn < 6; turn++) {
        Actions.invoke(focused(), const StageEncoderTurnIntent(1));
        await tester.pump();
        order.add(within());
      }
      expect(order, [
        'stage_menu_sessions',
        'stage_menu_sound',
        'stage_menu_instruments',
        'stage_menu_setup',
        'stage_menu_record',
        'stage_menu_backing',
      ]);
    });

    testWidgets('a tap on the scrim closes it', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await openMenu(tester);
      await tester.tapAt(
        tester.getBottomLeft(key('stage_menu_scrim')) + const Offset(20, -20),
      );
      await tester.pumpAndSettle();
      expect(key('stage_menu'), findsNothing);
    });

    testWidgets('Escape closes it', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await openMenu(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(key('stage_menu'), findsNothing);
    });
  });

  group('the edit panel over the stage (SEG-233)', () {
    const track = FxDestination.recordedTrack(1);
    const rig = LooperState(
      tracks: [
        Track(state: TrackState.playing, lengthFrames: 1000),
        Track(channel: 1, state: TrackState.playing, lengthFrames: 1000),
      ],
    );

    Future<StageEditCubit> open(WidgetTester tester) async {
      seed(rig);
      await pump(tester);
      final edits =
          tester.element(find.byType(TracksView)).read<StageEditCubit>()
            ..open(track);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('edit_panel')), findsOneWidget);
      return edits;
    }

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('its close button closes it', (tester) async {
      final edits = await open(tester);
      await tester.tap(find.byKey(const Key('edit_panel_close')));
      await settle(tester);
      expect(edits.state.open, isFalse);
      expect(find.byKey(const Key('edit_panel')), findsNothing);
    });

    testWidgets('opened again while it closes, it comes back', (tester) async {
      final edits = await open(tester);
      edits.dismiss();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      edits.open(track);
      await settle(tester);
      expect(edits.state.open, isTrue);
      expect(find.byKey(const Key('edit_panel')), findsOneWidget);
    });

    testWidgets('a tap on the loops above it closes it', (tester) async {
      final edits = await open(tester);
      await tester.tap(find.byKey(const Key('edit_panel_outside')));
      await settle(tester);
      expect(edits.state.open, isFalse);
    });

    testWidgets('Escape closes it', (tester) async {
      final edits = await open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(edits.state.open, isFalse);
    });

    testWidgets('it closes after eight idle seconds, and a touch restarts '
        'the wait', (tester) async {
      final edits = await open(tester);
      await tester.pump(const Duration(seconds: 6));
      await tester.tapAt(
        tester.getTopLeft(find.byKey(const Key('edit_panel'))) +
            const Offset(8, 8),
      );
      await tester.pump(const Duration(seconds: 6));
      expect(edits.state.open, isTrue);
      await tester.pump(const Duration(seconds: 3));
      await settle(tester);
      expect(edits.state.open, isFalse);
    });

    testWidgets('an encoder turn or press restarts the wait', (tester) async {
      final edits = await open(tester);
      for (final intent in const <Intent>[
        StageEncoderTurnIntent(1),
        StageEncoderPressIntent(),
      ]) {
        await tester.pump(const Duration(seconds: 6));
        Actions.invoke(FocusManager.instance.primaryFocus!.context!, intent);
      }
      await tester.pump(const Duration(seconds: 6));
      expect(edits.state.open, isTrue);
      await tester.pump(const Duration(seconds: 3));
      await settle(tester);
      expect(edits.state.open, isFalse);
    });

    testWidgets('the idle close waits while a page covers the stage', (
      tester,
    ) async {
      final edits = await open(tester);
      final navigator = Navigator.of(tester.element(find.byType(TracksView)))
        ..push(MaterialPageRoute<void>(builder: (_) => const SizedBox()));
      await settle(tester);
      await tester.pump(const Duration(seconds: 20));
      expect(edits.state.open, isTrue);
      navigator.pop();
      await settle(tester);
      await tester.pump(const Duration(seconds: 6));
      expect(edits.state.open, isTrue);
      await tester.pump(const Duration(seconds: 3));
      await settle(tester);
      expect(edits.state.open, isFalse);
    });

    testWidgets('the idle close waits while a ? bubble is open (SEG-290)', (
      tester,
    ) async {
      final edits = await open(tester);
      edits
        ..open(const FxDestination.liveInput(0))
        ..showTab(StageEditTab.mix);
      await settle(tester);
      await settle(tester);
      final l10n = tester.element(find.byKey(const Key('edit_panel'))).l10n;
      final bubble = find.byKey(const Key('explain_bubble'));
      await tester.tap(find.byKey(Key('explain_${l10n.soundHearLive}')));
      await settle(tester);
      await tester.pump(const Duration(seconds: 20));
      expect(edits.state.open, isTrue);
      expect(bubble, findsOneWidget);

      await tester.tapAt(const Offset(960, 20));
      await settle(tester);
      expect(bubble, findsNothing);
      await tester.pump(const Duration(seconds: 7));
      expect(edits.state.open, isTrue);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(edits.state.open, isFalse);
    });

    testWidgets('a ? bubble that goes with its tab gives the idle close back '
        '(SEG-290)', (tester) async {
      final edits = await open(tester);
      edits
        ..open(const FxDestination.liveInput(0))
        ..showTab(StageEditTab.mix);
      await settle(tester);
      await settle(tester);
      final l10n = tester.element(find.byKey(const Key('edit_panel'))).l10n;
      await tester.tap(find.byKey(Key('explain_${l10n.soundHearLive}')));
      await settle(tester);
      expect(find.byKey(const Key('explain_bubble')), findsOneWidget);
      edits.showTab(StageEditTab.effects);
      await settle(tester);
      expect(find.byKey(const Key('explain_bubble')), findsNothing);
      await tester.pump(const Duration(seconds: 8));
      await settle(tester);
      expect(edits.state.open, isFalse);
    });

    testWidgets('the idle close waits while the add sheet is open', (
      tester,
    ) async {
      // The sheet weighs each sound against the processing left.
      registerFallbackValue(<FxAddress, List<TrackEffect>>{});
      registerFallbackValue(<FxAddress, bool>{});
      when(() => repository.fxRoomNs).thenReturn(1 << 40);
      when(
        () => repository.fxGrowthNs(
          any(),
          chainSwitches: any(named: 'chainSwitches'),
        ),
      ).thenReturn(0);
      final edits = await open(tester);
      edits.startAdding();
      await settle(tester);
      expect(find.byKey(const Key('fx_add_layer')), findsOneWidget);
      await tester.pump(const Duration(seconds: 20));
      expect(edits.state.open, isTrue);
      await tester.tap(find.byKey(const Key('fx_add_cancel')));
      await settle(tester);
      expect(edits.state.adding, isFalse);
      expect(find.byKey(const Key('fx_add_layer')), findsNothing);
      edits.dismiss();
      await settle(tester);
    });

    testWidgets('locking the stage closes it', (tester) async {
      final edits = await open(tester);
      tester
          .element(find.byKey(const Key('stage_top_bar')))
          .read<StageLockCubit>()
          .lock();
      await settle(tester);
      expect(edits.state.open, isFalse);
    });
  });

  // SEG-233 round 3: the old FX features, drawn simply (FxParts,
  // FxChainOff, FxAllTracks, FxRackOptions, FxAddToRack, FxMySounds).
  group('the chain editor keeps the old FX features', () {
    const rack = FxRack(id: 'r1', name: 'Lead Crunch');
    final chain = <TrackEffect>[
      BuiltInEffect(type: TrackEffectType.drive, slotId: 'm0', rack: rack),
      BuiltInEffect(type: TrackEffectType.delay, slotId: 'm1', rack: rack),
      BuiltInEffect(type: TrackEffectType.reverb, slotId: 'd1'),
    ];

    LooperState rig({
      bool chainOn = true,
      List<Lane> lanes = const [Lane(inputChannel: 0)],
      List<TrackEffect>? effects,
      Set<FxAddress> held = const {},
    }) => LooperState(
      fxHeld: held,
      fxHoldNotice: held.toList(),
      status: const EngineStatus(inputChannels: 2),
      tracks: [
        const Track(state: TrackState.playing, lengthFrames: 1000),
        Track(
          channel: 1,
          state: TrackState.playing,
          lengthFrames: 1000,
          lanes: lanes,
          effects: effects ?? chain,
          chainEnabled: chainOn,
        ),
      ],
    );

    Future<StageEditCubit> openOn(
      WidgetTester tester,
      LooperState state, {
      FxDestination destination = const FxDestination.recordedTrack(1),
    }) async {
      registerFallbackValue(const FxAddress(stage: FxStage.track));
      registerFallbackValue(<FxAddress, List<TrackEffect>>{});
      registerFallbackValue(<FxAddress, bool>{});
      final effects = state.tracks[1].effects;
      when(() => repository.trackEffects(any())).thenReturn(effects);
      when(() => repository.laneCount(1))
          .thenReturn(state.tracks[1].lanes.length);
      when(() => repository.trackChainEnabled(any()))
          .thenReturn(state.tracks[1].chainEnabled);
      when(() => repository.allTrackChains()).thenReturn({
        1: FxChainEnvelope(
          chainEnabled: state.tracks[1].chainEnabled,
          entries: effects,
        ),
      });
      when(() => repository.fxChainHeld(any())).thenReturn(false);
      when(() => repository.fxRoomNs).thenReturn(1 << 40);
      when(
        () => repository.fxGrowthNs(
          any(),
          chainSwitches: any(named: 'chainSwitches'),
        ),
      ).thenReturn(0);
      // Refused writes: the test reads what was asked, not the save after.
      when(
        () => repository.setTrackChainEnabled(
          channel: any(named: 'channel'),
          enabled: any(named: 'enabled'),
        ),
      ).thenReturn(EngineResult.unsupported);
      when(
        () => repository.setRackEnabled(
          address: any(named: 'address'),
          rackId: any(named: 'rackId'),
          enabled: any(named: 'enabled'),
        ),
      ).thenReturn(EngineResult.unsupported);
      seed(state);
      await pump(tester);
      final edits =
          tester.element(find.byType(TracksView)).read<StageEditCubit>()
            ..open(destination);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      return edits;
    }

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('a track that records two inputs names them by input to pick '
        'whose effects it edits (FxParts)', (tester) async {
      final edits = await openOn(
        tester,
        rig(lanes: const [Lane(inputChannel: 0), Lane(inputChannel: 1)]),
      );
      expect(find.text('Effects on'), findsOneWidget);
      expect(find.text('Whole track'), findsOneWidget);
      expect(find.text('Input 1'), findsOneWidget);
      expect(find.text('Input 2'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey(('fx_part', FxTrackPart.part(1)))));
      await settle(tester);
      expect(edits.state.destination?.part, FxTrackPart.part(1));
      edits.dismiss();
      await settle(tester);
    });

    testWidgets('a recorded input keeps the name it was recorded from, and one '
        'switched off before recording is left out', (tester) async {
      final edits = await openOn(
        tester,
        rig(
          lanes: const [
            Lane(inputChannel: 0),
            Lane(inputChannel: 2, recordedInput: 1, lengthFrames: 96000),
            Lane(),
          ],
        ),
      );
      expect(find.text('Input 1'), findsOneWidget);
      expect(find.text('Input 2'), findsOneWidget);
      expect(find.text('Input 3'), findsNothing);
      expect(find.text('Input 0'), findsNothing);
      edits.dismiss();
      await settle(tester);
    });

    Future<void> doubleTap(WidgetTester tester, int tile) async {
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byKey(ValueKey(('edit_tile', tile))));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('a double tap on a setting puts it back to how the effect '
        'comes', (tester) async {
      final drive = BuiltInEffect(type: TrackEffectType.drive, slotId: 'd1');
      final edits = await openOn(
        tester,
        rig(
          effects: [
            drive.copyWith(params: [for (final _ in drive.params) 0.9]),
          ],
        ),
      );
      final index = fxEditorControls(drive).params.first;
      when(
        () => repository.setTrackEffectParam(
          channel: any(named: 'channel'),
          index: any(named: 'index'),
          param: any(named: 'param'),
          value: any(named: 'value'),
        ),
      ).thenReturn(EngineResult.unsupported);
      await doubleTap(tester, 0);
      verify(
        () => repository.setTrackEffectParam(
          channel: 1,
          index: 0,
          param: index,
          value: fxEntryKindSetting(
            drive,
            index,
            fxEntryParam(drive, index).defaultValue,
          ),
        ),
      ).called(1);
      await tester.pump(const Duration(seconds: 7));
      edits.dismiss();
      await settle(tester);
    });

    testWidgets('one input, no picker', (tester) async {
      final edits = await openOn(tester, rig());
      expect(find.text('Effects on'), findsNothing);
      edits.dismiss();
      await settle(tester);
    });

    testWidgets('the switch turns the chain off (FxChainOff)', (tester) async {
      final edits = await openOn(tester, rig());
      expect(find.byKey(const Key('fx_chain_off_note')), findsNothing);
      await tester.tap(find.byKey(const Key('fx_chain_switch')));
      await tester.pump();
      verify(() => repository.setTrackChainEnabled(channel: 1, enabled: false))
          .called(1);
      // The refused write's notice runs out.
      await tester.pump(const Duration(seconds: 7));
      edits.dismiss();
      await settle(tester);
    });

    testWidgets('an off chain says it is off and plays dry, and the '
        'encoder push turns it on (FxChainOff)', (tester) async {
      final edits = await openOn(tester, rig(chainOn: false));
      expect(find.byKey(const Key('fx_chain_off_note')), findsOneWidget);
      expect(find.textContaining('plays dry'), findsOneWidget);
      expect(find.byKey(const Key('fx_chain_add')), findsNothing);
      expect(find.text('Chain off'), findsOneWidget);
      Actions.invoke(
        FocusManager.instance.primaryFocus!.context!,
        const StageEncoderPressIntent(),
      );
      await tester.pump();
      verify(() => repository.setTrackChainEnabled(channel: 1, enabled: true))
          .called(1);
      await tester.pump(const Duration(seconds: 7));
      edits.dismiss();
      await settle(tester);
    });

    for (final (what, destination) in [
      ('an input', const FxDestination.liveInput(0)),
      ('a track', const FxDestination.recordedTrack(1)),
      ('a take', FxDestination.recordedTrack(1, part: FxTrackPart.part(1))),
    ]) {
      testWidgets('the chain of $what held off for room reads off, and its '
          'switch asks for on without storing off', (tester) async {
        final address = destination.address!;
        when(repository.allMonitors)
            .thenReturn({0: InputMonitor(input: 0, effects: chain)});
        when(() => repository.monitorEffects(0)).thenReturn(chain);
        when(() => repository.monitorChainEnabled(0)).thenReturn(true);
        when(() => repository.laneEffects(1, 1)).thenReturn(chain);
        when(() => repository.laneChainEnabled(1, 1)).thenReturn(true);
        when(() => repository.fxHeldChainFits(address)).thenReturn(false);
        final edits = await openOn(
          tester,
          rig(
            lanes: [
              const Lane(inputChannel: 0),
              Lane(inputChannel: 1, effects: chain),
            ],
            held: {address},
          ),
          destination: destination,
        );
        when(() => repository.fxChainHeld(address)).thenReturn(true);
        tester
            .element(find.byType(TracksView))
            .read<MonitorCubit>()
            .projectFromRepository();
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const Key('fx_chain_no_room')), findsOneWidget);
        expect(find.text('No processing left'), findsOneWidget);
        expect(find.text('Remove an effect'), findsOneWidget);
        expect(find.text('Push to turn the chain on'), findsNothing);
        expect(find.textContaining('plays dry'), findsNothing);
        expect(find.text('Chain off'), findsOneWidget);
        await tester.tap(find.byKey(const Key('fx_chain_switch')));
        await tester.pump();
        // Refused for room, so the switch the player left on stays on. The
        // panel says why, so the band does not.
        expect(find.byKey(const Key('notice_bar_text')), findsNothing);
        verifyNever(
          () => repository.setMonitorChainEnabled(
            input: any(named: 'input'),
            enabled: any(named: 'enabled'),
          ),
        );
        verifyNever(
          () => repository.setTrackChainEnabled(
            channel: any(named: 'channel'),
            enabled: any(named: 'enabled'),
          ),
        );
        verifyNever(
          () => repository.setLaneChainEnabled(
            channel: any(named: 'channel'),
            lane: any(named: 'lane'),
            enabled: any(named: 'enabled'),
          ),
        );
        await tester.pump(const Duration(seconds: 7));
        edits.dismiss();
        await settle(tester);
      });
    }

    for (final (what, others, said) in [
      (
        'the band leaves out that effects are off while the panel is open on '
            'the one chain that is',
        <FxAddress>{},
        false,
      ),
      (
        'the band says effects are off while the panel speaks for only one '
            'of them',
        {const FxAddress(stage: FxStage.allTracks)},
        true,
      ),
    ]) {
      testWidgets(what, (tester) async {
        const track = FxAddress(stage: FxStage.track, index: 1);
        when(() => repository.fxHeldChainFits(any())).thenReturn(false);
        final edits = await openOn(tester, rig(held: {track, ...others}));
        notices.raise(
          Notice(
            id: AppNoticeId.fxHeld,
            tone: NoticeTone.warning,
            title: (l10n) => l10n.fxHeldTitle,
          ),
        );
        addTearDown(() => notices.clear(AppNoticeId.fxHeld));
        await settle(tester);
        expect(find.text('Effects off'), said ? findsOneWidget : findsNothing);
        edits.dismiss();
        await settle(tester);
        expect(find.text('Effects off'), findsOneWidget);
      });
    }

    for (final (what, chainOn, fits) in [
      ('there is room for again', true, true),
      ('the player switched off', false, false),
    ]) {
      testWidgets('a held chain $what does not ask for another effect to be '
          'turned off', (tester) async {
        const address = FxAddress(stage: FxStage.track, index: 1);
        when(() => repository.fxHeldChainFits(address)).thenReturn(fits);
        final edits = await openOn(
          tester,
          rig(chainOn: chainOn, held: {address}),
        );
        expect(find.textContaining('plays dry'), findsOneWidget);
        expect(find.byKey(const Key('fx_chain_no_room')), findsNothing);
        expect(find.text('Chain off'), findsOneWidget);
        edits.dismiss();
        await settle(tester);
      });
    }

    Future<void> openRackMenu(WidgetTester tester) async {
      // The name itself: the line beside it is not the pill.
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey(('fx_rack_head', 'r1'))),
          matching: find.text('Lead Crunch'),
        ),
      );
      await settle(tester);
      await tester.tap(find.byKey(const Key('fx_rack_more')));
      await settle(tester);
      expect(find.byKey(const Key('fx_rack_options')), findsOneWidget);
    }

    // What a chain costs in these tests: 100 for each effect that is on, and
    // more the higher its settings.
    int cost(Map<FxAddress, List<TrackEffect>> chains) => [
      for (final fx in chains.values.expand((chain) => chain))
        if (fx is BuiltInEffect && fx.enabled && !(fx.rack?.bypassed ?? false))
          100 + (fx.params.fold<double>(0, (a, b) => a + b) * 100).round(),
    ].fold(0, (a, b) => a + b);

    final offDrive = BuiltInEffect(
      type: TrackEffectType.drive,
      slotId: 'd1',
      enabled: false,
    );
    final lowDrive = BuiltInEffect(type: TrackEffectType.drive, slotId: 'd1');
    for (final (what, effects, said, act) in [
      (
        'adding an effect',
        chain,
        'No processing left to add this',
        (WidgetTester tester, VoidCallback fill) async {
          tester
              .element(find.byType(TracksView))
              .read<StageEditCubit>()
              .startAdding();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await tester.tap(find.byKey(const Key('fx_add_singles')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          // The sheet weighed it when it opened; the room went after that.
          fill();
          await tester.tap(
            find.byKey(const ValueKey(('fx_add_single', 'drive'))),
          );
        },
      ),
      (
        'switching an effect on',
        [offDrive],
        'No processing left to turn this on',
        (WidgetTester tester, VoidCallback fill) async {
          fill();
          Actions.invoke(
            FocusManager.instance.primaryFocus!.context!,
            const StageEncoderPressIntent(),
          );
        },
      ),
      (
        'switching a rack on',
        [
          for (final fx in chain.take(2).cast<BuiltInEffect>())
            fx.copyWith(rack: rack.copyWith(bypassed: true)),
        ],
        'No processing left to turn this on',
        (WidgetTester tester, VoidCallback fill) async {
          await openRackMenu(tester);
          fill();
          await tester.tap(find.byKey(const Key('fx_rack_option_on')));
        },
      ),
      (
        'turning a setting up',
        [
          lowDrive.copyWith(params: [for (final _ in lowDrive.params) 0]),
        ],
        'No processing left for this setting',
        (WidgetTester tester, VoidCallback fill) {
          fill();
          return doubleTap(tester, 0);
        },
      ),
    ]) {
      testWidgets('$what with no room says so', (tester) async {
        final edits = await openOn(tester, rig(effects: effects));
        when(
          () => repository.fxGrowthNs(
            any(),
            chainSwitches: any(named: 'chainSwitches'),
          ),
        ).thenAnswer(
          (call) => cost(
            call.positionalArguments.first as Map<FxAddress, List<TrackEffect>>,
          ),
        );
        await act(tester, () {
          when(() => repository.fxRoomNs).thenReturn(0);
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text(said), findsOneWidget);
        await tester.pump(const Duration(seconds: 7));
        edits.dismiss();
        await settle(tester);
      });
    }

    testWidgets('All tracks has its own title (FxAllTracks)', (tester) async {
      final edits = await openOn(
        tester,
        rig(),
        destination: const FxDestination.allTracks(),
      );
      expect(find.text('All tracks'), findsWidgets);
      expect(find.text('Effects on all eight together'), findsOneWidget);
      expect(find.text('Effects on'), findsNothing);
      edits.dismiss();
      await settle(tester);
    });

    testWidgets("a rack's menu switches it, and names its rows "
        '(FxRackOptions)', (tester) async {
      final edits = await openOn(tester, rig());
      await openRackMenu(tester);
      expect(find.text('Rename'), findsOneWidget);
      expect(find.text('Add an effect to Lead Crunch'), findsOneWidget);
      expect(find.text('Save Lead Crunch as a sound'), findsOneWidget);
      expect(find.text('Remove Lead Crunch'), findsOneWidget);
      expect(
        tester.widget<Text>(find.text('Remove Lead Crunch')).style?.color,
        tester.element(find.byType(TracksView)).surface.rec,
      );
      await tester.tap(find.byKey(const Key('fx_rack_option_on')));
      await tester.pump();
      verify(
        () => repository.setRackEnabled(
          address: any(named: 'address'),
          rackId: 'r1',
          enabled: false,
        ),
      ).called(1);
      await tester.tap(find.byKey(const Key('fx_rack_option_rename')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('console_rename_sheet')), findsOneWidget);
      await tester.tap(find.byKey(const Key('console_rename_cancel')));
      await tester.pumpAndSettle();
      edits.dismiss();
      await settle(tester);
    });

    testWidgets('Add an effect opens the sheet on the rack, with Single '
        'effects only (FxAddToRack)', (tester) async {
      final edits = await openOn(tester, rig());
      await openRackMenu(tester);
      await tester.tap(find.byKey(const Key('fx_rack_option_add')));
      await settle(tester);
      expect(edits.state.adding, isTrue);
      expect(edits.state.rack, 'r1');
      expect(find.text('Add to Lead Crunch'), findsOneWidget);
      expect(find.byKey(const Key('fx_add_singles')), findsOneWidget);
      expect(find.byKey(const Key('fx_add_saved')), findsNothing);
      await tester.tap(find.byKey(const Key('fx_add_cancel')));
      await settle(tester);
      edits.dismiss();
      await settle(tester);
    });

    testWidgets("the idle close waits while a rack's menu is open, and "
        'starts again once it closes', (tester) async {
      final edits = await openOn(tester, rig());
      await openRackMenu(tester);
      await tester.pump(const Duration(seconds: 20));
      expect(edits.state.open, isTrue);
      expect(find.byKey(const Key('fx_rack_options')), findsOneWidget);
      await tester.tap(find.byKey(const Key('fx_options_scrim')));
      await settle(tester);
      expect(find.byKey(const Key('fx_rack_options')), findsNothing);
      await tester.pump(const Duration(seconds: 9));
      await settle(tester);
      expect(edits.state.open, isFalse);
    });

    testWidgets('closing the rack menu lets the rack go', (tester) async {
      final edits = await openOn(tester, rig());
      await openRackMenu(tester);
      await tester.tap(find.byKey(const Key('fx_options_scrim')));
      await settle(tester);
      expect(find.byKey(const Key('fx_rack_options')), findsNothing);
      // The ⋯ shows only on the chosen rack's name.
      expect(find.byKey(const Key('fx_rack_more')), findsNothing);
      edits.dismiss();
      await settle(tester);
    });

    testWidgets('a long chain scrolls inside the panel, and the '
        'block chosen scrolls into view', (tester) async {
      const big = FxRack(id: 'r8', name: 'Big rack');
      final long = <TrackEffect>[
        for (var i = 0; i < 8; i++)
          BuiltInEffect(type: TrackEffectType.delay, slotId: 'b$i', rack: big),
        BuiltInEffect(type: TrackEffectType.reverb, slotId: 'v1'),
      ];
      final edits = await openOn(tester, rig(effects: long));
      final row = tester.getRect(find.byKey(const Key('fx_chain_scroll')));
      final panel = tester.getRect(find.byKey(const Key('edit_panel')));
      expect(row.right, lessThanOrEqualTo(panel.right));
      expect(
        find.ancestor(
          of: find.byKey(const Key('fx_chain_scroll')),
          matching: find.byType(ClipRect),
        ),
        findsWidgets,
      );
      // The first block cut by the row's right edge.
      final cut = [for (var i = 0; i < 8; i++) 'b$i']
          .map((id) => find.byKey(ValueKey('fx_block_$id')))
          .firstWhere((block) {
            final rect = tester.getRect(block);
            return rect.left < row.right && rect.right > row.right;
          });
      await tester.tapAt(Offset(row.right - 30, tester.getCenter(cut).dy));
      // The scroll starts on the frame after the tap and takes 160 ms.
      await tester.pump();
      await settle(tester);
      await settle(tester);
      final shown = tester.getRect(cut);
      expect(shown.right, lessThanOrEqualTo(row.right + 0.5));
      expect(shown.left, greaterThanOrEqualTo(row.left - 0.5));
      edits.dismiss();
      await settle(tester);
    });

    EdgeFadeMask chainFade(WidgetTester tester) => tester.widget<EdgeFadeMask>(
      find.descendant(
        of: find.byKey(const Key('fx_chain_fade')),
        matching: find.byType(EdgeFadeMask),
      ),
    );

    testWidgets('a chain that fits has no fade at either edge', (tester) async {
      final edits = await openOn(tester, rig());
      await settle(tester);
      final fade = chainFade(tester);
      expect((fade.start, fade.end), (0.0, 0.0));
      edits.dismiss();
      await settle(tester);
    });

    testWidgets('a long chain fades its cards out at the right while cards '
        'follow, and at the left once scrolled, easing', (tester) async {
      const big = FxRack(id: 'r8', name: 'Big rack');
      final edits = await openOn(
        tester,
        rig(
          effects: [
            for (var i = 0; i < 8; i++)
              BuiltInEffect(
                type: TrackEffectType.delay,
                slotId: 'b$i',
                rack: big,
              ),
          ],
        ),
      );
      await settle(tester);
      var fade = chainFade(tester);
      expect((fade.start, fade.end), (0.0, 1.0));
      await tester.drag(
        find.byKey(const Key('fx_chain_scroll')),
        const Offset(-200, 0),
      );
      await settle(tester);
      fade = chainFade(tester);
      expect((fade.start, fade.end), (1.0, 1.0));
      // Back at the start the left fade eases out rather than popping.
      await tester.drag(
        find.byKey(const Key('fx_chain_scroll')),
        const Offset(2000, 0),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(chainFade(tester).start, inExclusiveRange(0, 1));
      await settle(tester);
      expect(chainFade(tester).start, 0.0);
      edits.dismiss();
      await settle(tester);
    });

    Future<FxPresetsCubit> withSounds(WidgetTester tester) async {
      final presets = tester
          .element(find.byType(TracksView))
          .read<FxPresetsCubit>();
      await presets.save(name: 'Warm', entries: [chain[2]]);
      await presets.save(name: 'Warmx', entries: [chain[2]]);
      return presets;
    }

    Future<void> openSoundMenu(WidgetTester tester, String name) async {
      await tester.tap(find.byKey(const Key('fx_chain_add')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('fx_add_saved')));
      await settle(tester);
      await tester.tap(find.byKey(ValueKey(('fx_sound_more', name))));
      await settle(tester);
      expect(find.byKey(const Key('fx_sound_menu')), findsOneWidget);
    }

    testWidgets('a rename to a name My sounds has says so and keeps the old '
        'name (FxMySounds)', (tester) async {
      final edits = await openOn(tester, rig());
      final presets = await withSounds(tester);
      await openSoundMenu(tester, 'Warm');
      await tester.tap(find.byKey(const Key('fx_sound_rename')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('x').first);
      await tester.pump();
      await tester.tap(find.text('Save').last);
      await tester.pumpAndSettle();
      expect(find.text('Already in My sounds'), findsOneWidget);
      expect(presets.state.map((p) => p.name), ['Warm', 'Warmx']);
      await tester.tap(find.byKey(const Key('console_rename_cancel')));
      await tester.pumpAndSettle();
      edits
        ..stopAdding()
        ..dismiss();
      await settle(tester);
    });

    testWidgets('Delete asks first, then the sound leaves My sounds '
        '(FxMySoundsDelete)', (tester) async {
      final edits = await openOn(tester, rig());
      final presets = await withSounds(tester);
      await openSoundMenu(tester, 'Warm');
      final surface = tester.element(find.byType(TracksView)).surface;
      Color? ink(Finder text) => tester.widget<AppText>(text).style?.color;
      // Delete reads red in the menu, in the surface's rec colour.
      expect(
        ink(
          find.descendant(
            of: find.byKey(const Key('fx_sound_delete')),
            matching: find.byType(AppText),
          ),
        ),
        surface.rec,
      );
      await tester.tap(find.byKey(const Key('fx_sound_delete')));
      await tester.pumpAndSettle();
      expect(find.text('Delete Warm?'), findsOneWidget);
      // The Delete button is in the destructive tone: a rec fill and a
      // white label.
      final confirm = find.byKey(const Key('fx_delete_sound_confirm'));
      final fill = tester
          .widgetList<Container>(
            find.descendant(of: confirm, matching: find.byType(Container)),
          )
          .map((c) => c.decoration)
          .whereType<BoxDecoration>()
          .first;
      expect(fill.color, surface.rec);
      expect(
        ink(find.descendant(of: confirm, matching: find.byType(AppText))),
        surface.onAccent,
      );
      await tester.tap(find.byKey(const Key('fx_delete_sound_cancel')));
      await tester.pumpAndSettle();
      expect(presets.state, hasLength(2));
      await tester.tap(find.byKey(const ValueKey(('fx_sound_more', 'Warm'))));
      await settle(tester);
      await tester.tap(find.byKey(const Key('fx_sound_delete')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('fx_delete_sound_confirm')));
      await tester.pumpAndSettle();
      expect(presets.state.map((p) => p.name), ['Warmx']);
      edits
        ..stopAdding()
        ..dismiss();
      await settle(tester);
    });
  });

  group('the touch lock (SEG-228)', () {
    Finder key(String name) => find.byKey(Key(name));

    testWidgets('a tap locks; touches reach nothing and show the hint', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
      await pump(tester);
      double hint() => tester
          .widget<AnimatedOpacity>(
            find.ancestor(
              of: key('stage_lock_hint'),
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .opacity;

      await tester.tap(key('stage_lock'));
      await tester.pump();
      // Lock turns into the unlock square; Menu folds away.
      await tester.pump(const Duration(milliseconds: 200));
      expect(key('stage_lock_shield'), findsOneWidget);
      expect(key('stage_unlock'), findsOneWidget);
      expect(key('stage_lock'), findsNothing);
      expect(hint(), 0);

      final cursor = control.state.cursor;
      await tester.tap(key('tracks_tile_1'), warnIfMissed: false);
      await tester.pump();
      expect(control.state.cursor, cursor);
      verifyNever(() => bloc.add(any()));
      expect(hint(), 1);
      await tester.pump(const Duration(seconds: 2));
      expect(hint(), 0);
    });

    testWidgets('a short press does not unlock; a one-second hold does', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.tap(key('stage_lock'));
      await tester.pump();

      final short = await tester.startGesture(
        tester.getCenter(key('stage_unlock')),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await short.up();
      await tester.pumpAndSettle();
      expect(key('stage_lock_shield'), findsOneWidget);

      final hold = await tester.startGesture(
        tester.getCenter(key('stage_unlock')),
      );
      // The first frame starts the fill; a second later it is full.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(key('stage_lock_shield'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 450));
      await hold.up();
      await tester.pumpAndSettle();
      expect(key('stage_lock_shield'), findsNothing);
      expect(key('stage_menu_button'), findsOneWidget);
    });

    testWidgets('Lock is a 64 px icon button named Lock beside Menu', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      final lock = tester.getRect(key('stage_lock'));
      expect(lock.size, const Size(64, 64));
      expect(
        find.descendant(of: key('stage_lock'), matching: find.byType(Text)),
        findsNothing,
      );
      expect(tester.getRect(key('stage_menu_button')).right, lock.left - 10);
      expect(
        tester.getSemantics(
          find.descendant(
            of: key('stage_lock'),
            matching: find.byType(FocusableTapTarget),
          ),
        ),
        isSemantics(label: 'Lock', isButton: true, hasTapAction: true),
      );
    });

    testWidgets('the loop mode and its rule stand right-aligned, 16 from '
        'Menu', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      final box = tester.getRect(key('stage_band_mode'));
      expect(tester.getRect(key('stage_band_mode_name')).right, box.right);
      expect(tester.getRect(key('stage_band_start_rule')).right, box.right);
      // The board's 24 less 8, past the readout's 6 of press padding.
      expect(
        tester.getRect(key('stage_menu_button')).left - box.right,
        closeTo(16 + 6, 0.01),
      );
    });

    testWidgets('locked, Menu fades where it sits and Lock is the white '
        'square in its place; the loop mode does not move', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      final before = tester.getRect(key('stage_lock'));
      final mode = tester.getRect(key('stage_band_mode'));
      await tester.tap(key('stage_lock'));
      await tester.pumpAndSettle();
      expect(tester.getRect(key('stage_unlock')), before);
      expect(
        find.bySemanticsLabel('Locked. Hold for one second to unlock.'),
        findsOneWidget,
      );
      expect(find.semantics.byLabel('Menu'), findsNothing);
      expect(tester.getRect(key('stage_band_mode')), mode);
    });

    testWidgets('a hold grows the pill over the loop mode, which fades '
        'without moving and comes back as the pill closes', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      final mode = tester.getRect(key('stage_band_mode'));
      await tester.tap(key('stage_lock'));
      await tester.pumpAndSettle();
      double modeOpacity() => tester
          .widget<Opacity>(
            find
                .ancestor(
                  of: key('stage_band_mode'),
                  matching: find.byType(Opacity),
                )
                .first,
          )
          .opacity;
      expect(modeOpacity(), 1);
      final hold = await tester.startGesture(
        tester.getCenter(key('stage_unlock')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(modeOpacity(), 0);
      expect(tester.getRect(key('stage_band_mode')), mode);
      expect(tester.getRect(key('stage_unlock')).left, lessThan(mode.right));
      await hold.up();
      await tester.pumpAndSettle();
      expect(modeOpacity(), 1);
      expect(tester.getRect(key('stage_band_mode')), mode);
    });

    testWidgets('a hold grows the square to its left into the pill; let go '
        'early, it drains and shrinks back', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.tap(key('stage_lock'));
      await tester.pumpAndSettle();
      final square = tester.getRect(key('stage_unlock'));
      final hold = await tester.startGesture(square.center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final growing = tester.getRect(key('stage_unlock'));
      expect(growing.right, square.right);
      expect(growing.width, greaterThan(64));
      await tester.pump(const Duration(milliseconds: 100));
      // The pill fits its words; the fit test measures its padding in Inter.
      final pill = tester.getRect(key('stage_unlock'));
      expect(pill.right, square.right);
      expect(pill.width, greaterThan(64));
      expect(growing.width, lessThan(pill.width));
      expect(find.text('Hold to unlock'), findsOneWidget);

      await hold.up();
      // The fill drains first, in 150 ms; the pill keeps its width.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getRect(key('stage_unlock')).width, pill.width);
      await tester.pumpAndSettle();
      expect(tester.getRect(key('stage_unlock')), square);
      expect(find.text('Hold to unlock'), findsNothing);
      expect(key('stage_lock_shield'), findsOneWidget);
    });

    testWidgets('over a foot view, the lift after a full hold does nothing', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.tap(key('stage_lock'));
      await tester.pumpAndSettle();
      control.setMode(InteractionMode.mixer);
      await tester.pumpAndSettle();
      final hold = await tester.startGesture(
        tester.getCenter(key('stage_unlock')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1100));
      expect(key('stage_lock_shield'), findsNothing);
      await hold.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('with reduced motion the pill opens and closes at once', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pump();
      await tester.tap(key('stage_lock'));
      await tester.pump();
      final square = tester.getRect(key('stage_unlock'));
      expect(square.width, 64);
      final hold = await tester.startGesture(square.center);
      await tester.pump();
      expect(tester.getRect(key('stage_unlock')).width, greaterThan(64));
      await hold.up();
      await tester.pump();
      expect(tester.getRect(key('stage_unlock')), square);
    });

    testWidgets('locking closes an open menu', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.tap(key('stage_menu_button'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(key('stage_menu'), findsOneWidget);
      tester.element(key('stage_top_bar')).read<StageLockCubit>().lock();
      await tester.pumpAndSettle();
      expect(key('stage_menu'), findsNothing);
    });

    testWidgets('the close button closes the menu with its motion', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.tap(key('stage_menu_button'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(key('stage_menu_button'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      // Halfway out, the sheet is still there, fading.
      expect(key('stage_menu'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(key('stage_menu'), findsNothing);
    });

    testWidgets('a second tap while the menu closes does nothing', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      final pushed = <Route<dynamic>>[];
      await pump(tester, navigatorObservers: [_PushObserver(pushed.add)]);
      pushed.clear();
      await tester.tap(key('stage_menu_button'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(key('stage_menu_sessions'));
      await tester.tap(key('stage_menu_setup'), warnIfMissed: false);
      expect(pushed, hasLength(1));
      segnoNavigatorKey.currentState!.removeRoute(pushed.single);
      await tester.pumpAndSettle();
    });

    testWidgets('the encoder closes the menu and moves between its entries', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.tap(key('stage_menu_button'));
      await tester.pump(const Duration(milliseconds: 200));
      BuildContext focused() => FocusManager.instance.primaryFocus!.context!;
      Actions.invoke(focused(), const StageEncoderTurnIntent(1));
      await tester.pump();
      // The first turn lands on the menu's first entry, inside the sheet.
      final sheet = tester.element(key('stage_menu'));
      var inSheet = false;
      (focused() as Element).visitAncestorElements((element) {
        inSheet = element == sheet;
        return !inSheet;
      });
      expect(inSheet, isTrue);
      Actions.invoke(focused(), const StageEncoderPressIntent());
      await tester.pumpAndSettle();
      expect(key('stage_menu'), findsNothing);
    });

    testWidgets('Menu takes no tap while it turns into the unlock button', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.tap(key('stage_lock'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tap(key('stage_menu_button'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(key('stage_menu'), findsNothing);
    });

    testWidgets('an encoder press on the locked stage shows how to unlock', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.tap(key('stage_lock'));
      await tester.pumpAndSettle();
      final lock = tester.element(key('stage_top_bar')).read<StageLockCubit>();
      expect(lock.state.hint, isFalse);
      Actions.invoke(
        FocusManager.instance.primaryFocus!.context!,
        const StageEncoderPressIntent(),
      );
      expect(lock.state.hint, isTrue);
      await tester.pump(StageLockCubit.hintTime);
    });

    testWidgets('the band buttons are named buttons', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      for (final name in const ['stage_menu_button', 'stage_lock']) {
        final node = tester.getSemantics(
          find.descendant(
            of: key(name),
            matching: find.byType(FocusableTapTarget),
          ),
        );
        expect(node, isSemantics(isButton: true, hasTapAction: true));
        expect(node.label, isNotEmpty);
      }
    });
  });

  group('Settings opens as a route over the stage', () {
    testWidgets("from the band's menu", (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.tap(find.byKey(const Key('stage_menu_button')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const Key('stage_menu_setup')));
      await tester.pumpAndSettle();
      expect(find.byType(SetupHomePage), findsOneWidget);
    });
  });

  testWidgets('a refused Tempo pedal says why, and a refused Clear tempo that '
      'it was not cleared', (tester) async {
    seed(
      const LooperState(
        status: EngineStatus(isConnected: true, devicePresent: true),
        tracks: [Track()],
        transport: TransportState(
          tempoBpm: 120,
          tempoSource: TempoSource.manual,
        ),
        tempoFollow: TempoFollowState.busy,
      ),
    );
    await pump(tester);
    control.setMode(InteractionMode.tempo);
    await tester.pump();
    control.activateFootTempoPedal(PedalButton.undo);
    await tester.pump();
    final l10n = lookupAppLocalizations(const Locale('en'));
    final why = l10n.readoutPanelBusy;
    var notice = notices.state.message!.notice;
    expect(notice.id, AppNoticeId.tempoRefused);
    expect(notice.title(l10n), why);

    control.activateFootTempoPedal(PedalButton.clear, hold: true);
    await tester.pump();
    notice = notices.state.message!.notice;
    expect(notice.id, AppNoticeId.tempoClearRefused);
    expect(notice.title(l10n), l10n.loopTempoClearRefused);
    expect(notice.body!(l10n), why);
    notices.clear(AppNoticeId.tempoClearRefused);
    await tester.pump(const Duration(seconds: 10));
  });

  for (final activation in [
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.space,
  ]) {
    testWidgets(
      'Foot Mixer focused pedals activate with ${activation.debugName}',
      (tester) async {
        seed(const LooperState(tracks: [Track()]));
        await pump(tester);
        control.setMode(InteractionMode.mixer);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        Focus.of(tester.element(find.byKey(const Key('foot_cell_mode'))))
            .requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(activation);
        await tester.pump();
        expect(control.state.mode, InteractionMode.record);
        verifyNever(() => bloc.add(const LooperPlayAllPressed()));
      },
    );
  }

  testWidgets(
    'Foot Mixer preserves modifier shortcuts and blocks plain transport',
    (tester) async {
      seed(const LooperState(tracks: [Track()]));
      final passedKeys = <LogicalKeyboardKey>[];
      await pump(
        tester,
        onAncestorKey: (_, event) {
          if (event is KeyDownEvent) passedKeys.add(event.logicalKey);
          return KeyEventResult.ignored;
        },
      );
      control.setMode(InteractionMode.mixer);
      await tester.pump();
      for (final modifier in [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.metaLeft,
      ]) {
        passedKeys.clear();
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        verify(() => bloc.add(const LooperUndoPressed(0))).called(1);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
        verify(session.save).called(1);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
        expect(passedKeys, contains(LogicalKeyboardKey.keyQ));
        await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
        expect(control.state.mode, InteractionMode.mixer);
        await tester.sendKeyUpEvent(modifier);
      }
      passedKeys.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
      expect(passedKeys, isEmpty);
      expect(control.state.cursor, 0);
      verifyNever(() => bloc.add(const LooperPlayAllPressed()));
      verifyNever(() => bloc.add(const LooperPlayPressed(0)));
    },
  );

  testWidgets('Foot Mixer refusal is visible above the real Settings tray', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    seed(
      const LooperState(
        tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
      ),
    );
    when(() => repository.trackMuted(0)).thenReturn(false);
    when(() => repository.setMute(muted: true))
        .thenReturn(EngineResult.invalid);
    when(() => repository.setTunerInput(input: any(named: 'input')))
        .thenReturn(EngineResult.ok);
    when(() => repository.laneMuted(any(), any())).thenReturn(false);
    when(() => repository.fxRecipesSettled).thenReturn(true);
    when(() => repository.laneEffects(any(), any())).thenReturn(const []);
    when(() => repository.laneChainEnabled(any(), any())).thenReturn(true);
    when(() => repository.laneChainInheritedFrom(any(), any()))
        .thenReturn(const []);
    await pump(tester);
    control.setMode(InteractionMode.mixer);
    await tester.pump();
    await control.toggleFootMixerMute();
    await tester.pumpAndSettle();
    expect(
      said.titles,
      contains('The Mixer change could not be completed. Try again.'),
    );
    expect(control.state.footMixerFailure, 1);
    expect(tester.takeException(), isNull);
    notices.clear(AppNoticeId.footMixerFailure);
    await tester.pump(const Duration(seconds: 10));
  });

  group('Reverse', () {
    void pin(WidgetTester tester) {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }

    testWidgets('a refused toggle shows its notice once', (tester) async {
      pin(tester);
      seed(
        const LooperState(
          tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
        ),
      );
      when(() => repository.toggleReverse(channel: any(named: 'channel')))
          .thenAnswer((_) async => EngineResult.invalid);
      await pump(tester);
      control.setMode(InteractionMode.reverse);
      await tester.pump();
      await control.toggleFootReverseTrack(0);
      await tester.pumpAndSettle();
      expect(
        said.titles,
        contains('The track could not be turned around. Try again.'),
      );
      expect(control.state.footReverseFailure, 1);
      notices.clear(AppNoticeId.footReverseFailure);
      await tester.pump(const Duration(seconds: 10));
    });
  });

  group("the band's foot mode chip", () {
    for (final (mode, en, es) in [
      (InteractionMode.mixer, 'MIXER MODE', 'MODO MEZCLADOR'),
      (InteractionMode.multiply, 'MULTIPLY MODE', null),
    ]) {
      testWidgets('names ${mode.name} in words', (tester) async {
        seed(const LooperState(tracks: [Track()]));
        await pump(tester);
        control.setMode(mode);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('stage_foot_mode')),
            matching: find.text(en),
          ),
          findsOneWidget,
        );
        if (es == null) return;
        await pump(tester, locale: const Locale('es'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('stage_foot_mode')),
            matching: find.text(es),
          ),
          findsOneWidget,
        );
      });
    }

    testWidgets('every text of the band is in the display font', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      final texts = tester.widgetList<RichText>(
        find.descendant(
          of: find.byKey(const Key('stage_top_bar')),
          matching: find.byType(RichText),
        ),
      );
      expect(texts, isNotEmpty);
      for (final text in texts) {
        expect(
          text.text.style?.fontFamily,
          SurfaceTheme.displayFont,
          reason: text.text.toPlainText(),
        );
      }
    });

    testWidgets('Mute shows the chip with a pedal connected too, over the '
        'track columns, and a tap goes back to Record', (tester) async {
      whenListen(
        pedalStatus,
        const Stream<PedalState>.empty(),
        initialState: const PedalState(status: PedalLinkStatus.connected),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      final chip = find.byKey(const Key('stage_foot_mode'));
      expect(chip, findsNothing);
      control.setMode(InteractionMode.mute);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: chip, matching: find.text('MUTE MODE')),
        findsOneWidget,
      );
      expect(find.byType(TrackColumn), findsWidgets);

      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(control.state.mode, InteractionMode.record);
      expect(chip, findsNothing);
    });

    for (final mode in [InteractionMode.reverse, InteractionMode.peel]) {
      testWidgets('a tap leaves ${mode.name} for Tracks, with no pedal '
          'board plugged in', (tester) async {
        seed(
          const LooperState(
            tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
          ),
        );
        await pump(tester);
        control.setMode(mode);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('stage_foot_mode')));
        await tester.pumpAndSettle();
        expect(control.state.mode, InteractionMode.record);
        expect(find.byKey(const Key('stage_foot_mode')), findsNothing);
      });
    }

    testWidgets('a tap leaves a mode entered from Mute for Mute', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      control
        ..setMode(InteractionMode.mute)
        ..setMode(InteractionMode.peel);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('stage_foot_mode')));
      await tester.pumpAndSettle();
      expect(control.state.mode, InteractionMode.mute);
    });
  });

  testWidgets('a keyboard Undo in Peel brings back the peeled layer, not the '
      "selected track's own edit (SEG-157)", (tester) async {
    seed(
      const LooperState(
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 48000),
          Track(
            channel: 1,
            state: TrackState.playing,
            lengthFrames: 48000,
            historySeq: 7,
          ),
        ],
      ),
    );
    await pump(tester);
    control.setMode(InteractionMode.peel);
    await tester.pump();
    Future<void> undo() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    }

    when(
      () => repository.undo(
        channel: any(named: 'channel'),
        restoresClear: any(named: 'restoresClear'),
      ),
    ).thenReturn(EngineResult.ok);
    await undo();
    verifyNever(() => bloc.add(const LooperUndoPressed(0)));
    verifyNever(
      () => repository.undo(
        channel: any(named: 'channel'),
        restoresClear: any(named: 'restoresClear'),
      ),
    );
    control.emit(
      control.state.copyWith(footPeeled: const [(channel: 1, seq: 7)]),
    );
    await undo();
    verifyNever(() => bloc.add(const LooperUndoPressed(0)));
    verify(() => repository.undo(channel: 1, restoresClear: false)).called(1);

    // Redo goes through the controls too, which see what it peels again.
    when(() => repository.redo(channel: any(named: 'channel')))
        .thenReturn(EngineResult.ok);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    verifyNever(() => bloc.add(const LooperRedoPressed(0)));
    verify(() => repository.redo()).called(1);
  });

  testWidgets('Peel shows its surface and says why a press peeled nothing', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    seed(
      const LooperState(
        tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
      ),
    );
    await pump(tester);
    control.setMode(InteractionMode.peel);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('foot_peel_view')), findsOneWidget);
    control.peelFootPeelTrack(0);
    await tester.pumpAndSettle();
    expect(
      said.titles,
      contains('Only the original take remains: there is no overdub to peel.'),
    );
    verifyNever(() => repository.peel(channel: any(named: 'channel')));
    expect(tester.takeException(), isNull);
    notices.clear(AppNoticeId.footPeelRefused);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('an assigned Peel says why it removed nothing, outside the '
      'Peel surface', (tester) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    seed(
      const LooperState(
        tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
      ),
    );
    pedalLink.hello();
    await tester.runAsync(
      () => control.setPedalSetup(
        const PedalSetup().withCustom(
          PedalButton.clear,
          bank: 0,
          pair: const ControlGesturePair(
            press: TrackOperationAction(
              operation: TrackOperation.peel,
              scope: SelectedTrackScope(),
            ),
          ),
        ),
      ),
    );
    await pump(tester);
    control.setMode(InteractionMode.custom);
    await tester.pumpAndSettle();
    pedalLink.press(PedalButton.clear, down: true);
    await tester.pump(const Duration(milliseconds: 50));
    pedalLink.press(PedalButton.clear, down: false);
    // The pedal events arrive on a real stream; let them land.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(control.state.mode, InteractionMode.custom);
    expect(
      said.titles,
      contains('Only the original take remains: there is no overdub to peel.'),
    );
    verifyNever(() => repository.peel(channel: any(named: 'channel')));
    notices.clear(AppNoticeId.footPeelRefused);
    await tester.pump(const Duration(seconds: 10));
  });

  for (final (operation, notice, toast) in [
    (
      TrackOperation.fade,
      'The track is empty: there is nothing to fade.',
      AppNoticeId.footFadeFailure,
    ),
    (
      TrackOperation.reverse,
      'The track is empty: there is nothing to turn around.',
      AppNoticeId.footReverseFailure,
    ),
  ]) {
    testWidgets('an assigned ${operation.name} aimed at an empty track says '
        'so outside its surface', (tester) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      seed(const LooperState(tracks: [Track()]));
      pedalLink.hello();
      await tester.runAsync(
        () => control.setPedalSetup(
          const PedalSetup().withCustom(
            PedalButton.clear,
            bank: 0,
            pair: ControlGesturePair(
              press: TrackOperationAction(
                operation: operation,
                scope: const SelectedTrackScope(),
              ),
            ),
          ),
        ),
      );
      await pump(tester);
      control.setMode(InteractionMode.custom);
      await tester.pumpAndSettle();
      pedalLink.press(PedalButton.clear, down: true);
      await tester.pump(const Duration(milliseconds: 50));
      pedalLink.press(PedalButton.clear, down: false);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(control.state.mode, InteractionMode.custom);
      expect(said.titles, contains(notice));
      notices.clear(toast);
      await tester.pump(const Duration(seconds: 10));
    });
  }

  testWidgets('Custom shows its face, and an on-screen press on an '
      'assignment this build cannot run says so', (tester) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    seed(const LooperState(tracks: [Track()]));
    pedalLink.hello();
    await tester.runAsync(
      () => control.setPedalSetup(
        const PedalSetup().withCustom(
          PedalButton.clear,
          bank: 0,
          pair: const ControlGesturePair(
            press: UnavailableAction('future:thing'),
          ),
        ),
      ),
    );
    await pump(tester);
    control.setMode(InteractionMode.custom);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('foot_custom_view')), findsOneWidget);
    await tester.tap(find.byKey(const Key('foot_pedal_clear')));
    await tester.pumpAndSettle();
    expect(
      said.titles,
      contains(
        "This control's action isn't available in this version. "
        'Reassign it.',
      ),
    );
    expect(control.state.assignedActionFailure, 1);
    notices.clear(AppNoticeId.assignedActionRefused);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('an assigned Record performance refused without a reason of '
      "the recorder's own names the action", (tester) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    seed(const LooperState(tracks: [Track()]));
    when(performanceRecorder.toggleArm)
        .thenAnswer((_) async => (accepted: false, announced: false));
    final toggles = answerPerformanceToggles(control, performanceRecorder);
    addTearDown(() => unawaited(toggles.cancel()));
    pedalLink.hello();
    await tester.runAsync(
      () => control.setPedalSetup(
        const PedalSetup().withCustom(
          PedalButton.stop,
          bank: 0,
          pair: const ControlGesturePair(
            press: CommandAction(ControlCommand.recordPerformance),
          ),
        ),
      ),
    );
    await pump(tester);
    control.setMode(InteractionMode.custom);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      pedalLink.press(PedalButton.stop, down: true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      pedalLink.press(PedalButton.stop, down: false);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(
      said.titles,
      contains(l10n.assignedActionRefused(l10n.actionRecordPerformance)),
    );
    expect(control.state.assignedActionFailure, 1);
    verify(performanceRecorder.toggleArm).called(1);
    notices.clear(AppNoticeId.assignedActionRefused);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a refused assignment is named in its notice', (tester) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    seed(
      const LooperState(
        tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
      ),
    );
    when(() => repository.undo(channel: any(named: 'channel')))
        .thenReturn(EngineResult.invalid);
    const undo = TrackOperationAction(
      operation: TrackOperation.undo,
      scope: FixedTrackScope(0),
    );
    pedalLink.hello();
    await tester.runAsync(
      () => control.setPedalSetup(
        const PedalSetup().withCustom(
          PedalButton.clear,
          bank: 0,
          pair: const ControlGesturePair(press: undo),
        ),
      ),
    );
    await pump(tester);
    control.setMode(InteractionMode.custom);
    await tester.pumpAndSettle();
    pedalLink.press(PedalButton.clear, down: true);
    await tester.pump(const Duration(milliseconds: 50));
    pedalLink.press(PedalButton.clear, down: false);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(
      said.titles,
      contains(
        l10n.assignedActionRefused(controlActionLabel(l10n, const [], undo)),
      ),
    );
    expect(control.state.assignedActionFailure, 1);
    notices.clear(AppNoticeId.assignedActionRefused);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('the foot Tuner shows its face, and an arm the engine '
      'refuses says so (#1229)', (tester) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    seed(
      const LooperState(
        status: EngineStatus(inputChannels: 2),
        tracks: [Track()],
      ),
    );
    when(() => repository.setTunerInput(input: any(named: 'input')))
        .thenReturn(EngineResult.ok);
    when(() => repository.setTunerMute(any())).thenReturn(EngineResult.invalid);
    await pump(tester);
    control.setMode(InteractionMode.tuner);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('foot_tuner_view')), findsOneWidget);
    expect(said.titles, contains('The tuner could not start. Try again.'));
    control.setMode(InteractionMode.record);
    await tester.pumpAndSettle();
    verify(() => repository.setTunerInput(input: -1)).called(1);
    notices.clear(AppNoticeId.footTunerRefused);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('the layer badge drops by one when a Peel removes a layer', (
    tester,
  ) async {
    final states = StreamController<LooperState>.broadcast();
    addTearDown(states.close);
    LooperState peeled(int depth) => LooperState(
      tracks: [
        Track(state: TrackState.playing, lengthFrames: 48000, peelDepth: depth),
      ],
    );
    when(() => bloc.state).thenReturn(peeled(2));
    when(() => repository.state).thenReturn(peeled(2));
    whenListen(bloc, states.stream, initialState: peeled(2));
    await pump(tester);
    Finder layers(String figure) => find.descendant(
      of: find.byKey(const Key('tracks_layers_0')),
      matching: find.text(figure),
    );
    expect(layers('3'), findsOneWidget);
    // A peel leaves the undo depth alone; the audible layer count drops.
    when(() => bloc.state).thenReturn(peeled(1));
    states.add(peeled(1));
    await tester.pump();
    await tester.pump();
    expect(layers('2'), findsOneWidget);
  });

  group('Multiply / Divide (#1168)', () {
    testWidgets('a sub-bar loop reads its beats on the stage', (tester) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      // A sole 1-bar loop of 4/4 halved: 2 beats, no whole bar.
      seed(
        const LooperState(
          transport: TransportState(
            deviceRunning: true,
            masterLengthFrames: 48000,
            loopBeats: 2,
          ),
          status: EngineStatus(sampleRate: 48000),
          tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
        ),
      );
      await pump(tester);
      expect(
        find.bySemanticsLabel(RegExp('Track 1, 2 beats, 1 layer')),
        findsWidgets,
      );
    });

    testWidgets('the surface replaces the columns, and a refused edit shows '
        'its own notice once', (tester) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      seed(
        const LooperState(
          tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
        ),
      );
      when(
        () => repository.editLength(
          channel: any(named: 'channel'),
          edit: any(named: 'edit'),
        ),
      ).thenAnswer((_) async => EngineResult.modeMismatch);
      await pump(tester);
      control.setMode(InteractionMode.divide);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('foot_length_view')), findsOneWidget);
      control.activateFootLengthPedal(PedalButton.clear); // Last half
      await tester.pumpAndSettle();
      expect(
        said.titles,
        contains(
          'That length does not fit the other loops or the current tempo.',
        ),
      );
      expect(control.state.footLengthFailure, 1);
      notices.clear(AppNoticeId.footLengthRefused);
      await tester.pump(const Duration(seconds: 10));
    });
  });

  testWidgets('renders a tile per track', (tester) async {
    seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
    await pump(tester);

    expect(find.byKey(const Key('tracks_tile_0')), findsOneWidget);
    expect(find.byKey(const Key('tracks_tile_1')), findsOneWidget);
  });

  testWidgets('the stage has no settings tray or pull handle', (tester) async {
    seed(const LooperState(tracks: [Track()]));
    await pump(tester);

    expect(find.byKey(const Key('settingsTray_handle')), findsNothing);
  });

  testWidgets('G reaches Sound', (tester) async {
    seed(const LooperState(tracks: [Track()]));
    final pushed = <Route<dynamic>>[];
    await pump(tester, navigatorObservers: [_PushObserver(pushed.add)]);
    pushed.clear();

    await tester.sendKeyEvent(LogicalKeyboardKey.keyG);

    expect(tester.takeException(), isNull);
    expect(pushed, hasLength(1));
    expect(pushed.single.settings.name, segnoSoundRouteName);
    // The editor itself is covered by its own tests; take the route down
    // before it builds against this test's providers.
    segnoNavigatorKey.currentState!.removeRoute(pushed.single);
    await tester.pumpAndSettle();
  });

  group('the footer opens the Loop settings tabs (#1653, #1659)', () {
    // [keys] are tapped in order; the last one pushes the route.
    Future<LoopSettingsTab> opened(
      WidgetTester tester,
      List<String> keys,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      final pushed = <Route<dynamic>>[];
      await pump(tester, navigatorObservers: [_PushObserver(pushed.add)]);
      pushed.clear();

      for (final key in keys) {
        // A frame between taps, so the panel a tap opens is there for the
        // next; none after the last, which pushes the route.
        await tester.pump();
        await tester.tap(find.byKey(Key(key)));
      }
      expect(pushed, hasLength(1));
      final route = pushed.single as PageRouteBuilder<void>;
      expect(route.settings.name, segnoLoopSettingsRouteName);
      final built = route.pageBuilder(
        tester.element(find.byType(TracksView)),
        kAlwaysCompleteAnimation,
        kAlwaysCompleteAnimation,
      );
      // Setup opens as a sheet by default; the page is the sheet's child.
      final page =
          (built is SetupSheetPage ? built.child : built) as LoopSettingsPage;
      // The pages are covered by their own tests; take the route down
      // before it builds against this test's providers.
      segnoNavigatorKey.currentState!.removeRoute(route);
      await tester.pumpAndSettle();
      return page.initial;
    }

    testWidgets("the tempo panel's All loop settings closes the panel and "
        'opens the Tempo & click tab (SEG-194)', (tester) async {
      expect(
        await opened(tester, ['stage_band_bpm', 'stage_tempo_all_settings']),
        LoopSettingsTab.tempo,
      );
      expect(find.byKey(const Key('stage_tempo_panel')), findsNothing);
    });

    testWidgets('the mode pill opens the Loop mode tab', (tester) async {
      expect(await opened(tester, ['stage_band_mode']), LoopSettingsTab.mode);
    });

    testWidgets('both are named buttons', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      for (final key in ['stage_band_tempo', 'stage_band_mode']) {
        final node = tester.getSemantics(
          find.ancestor(
            of: find.byKey(Key(key)),
            matching: find.byType(FocusableTapTarget),
          ),
        );
        expect(node, isSemantics(isButton: true, hasTapAction: true));
        expect(node.label, isNotEmpty);
      }
    });
  });

  group("the band's tempo opens the tempo panel (SEG-232)", () {
    const manual = TransportState(
      tempoBpm: 84,
      tempoSource: TempoSource.manual,
    );
    final surface = AppTheme.neon.extension<SurfaceTheme>()!;

    Finder key(String name) => find.byKey(Key(name));

    Future<void> open(WidgetTester tester) async {
      await tester.tap(key('stage_band_bpm'));
      await tester.pump();
      // Its 160 ms opening motion.
      await tester.pump(const Duration(milliseconds: 200));
    }

    testWidgets("a double tap puts the click's pan back in the middle", (
      tester,
    ) async {
      backingMix = stageBackingMix(
        const BackingMixState(clickPan: -0.5, clickPanReady: true),
      );
      seed(const LooperState(tracks: [Track()], transport: manual));
      await pump(tester);
      await open(tester);
      final slider = tester.widget<StagePanelSlider>(key('stage_click_pan'));
      expect(slider.value, 0.25);
      slider.onReset!();
      verify(() => backingMix.setClickPan(0)).called(1);
      slider.onChanged(1);
      verify(() => backingMix.setClickPan(1)).called(1);
    });

    /// The panel button under [name], whose tap is null while it can't be
    /// used.
    StagePanelButton button(WidgetTester tester, String name) =>
        tester.widget<StagePanelButton>(
          find
              .descendant(
                of: key(name),
                matching: find.byType(StagePanelButton),
                matchRoot: true,
              )
              .first,
        );

    /// The focus node of the panel control under [name].
    FocusNode focusOf(WidgetTester tester, String name) => Focus.of(
      tester.element(
        find
            .descendant(of: key(name), matching: find.byType(GestureDetector))
            .first,
      ),
    );

    testWidgets('under the band, over the stage, and no route is pushed', (
      tester,
    ) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      final pushed = <Route<dynamic>>[];
      await pump(tester, navigatorObservers: [_PushObserver(pushed.add)]);
      pushed.clear();
      expect(key('stage_tempo_panel'), findsNothing);

      await open(tester);

      expect(pushed, isEmpty);
      expect(key('stage_tempo_panel'), findsOneWidget);
      // The stage is still drawn behind it.
      expect(key('stage_track_run'), findsOneWidget);
      final panel = tester.getRect(key('stage_tempo_panel'));
      final band = tester.getRect(key('stage_top_bar'));
      expect(panel.right, band.right - StageTopBar.bandInset);
      expect(panel.top, greaterThan(band.bottom));
      expect(key('stage_band_bpm'), findsOneWidget);
      expect(tester.widget<AppText>(key('stage_tempo_figure')).data, '84');
      expect(find.text('BPM · 4/4'), findsOneWidget);
      expect(find.text('4/4 · All loop settings ›'), findsOneWidget);
    });

    testWidgets('minus and plus set the tempo a BPM down and up', (
      tester,
    ) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);

      await tester.tap(key('stage_tempo_plus'));
      verify(() => tempo.setTempo(85)).called(1);
      // The live tempo still reads 84: the next step builds on the 85 the
      // last one asked for.
      await tester.tap(key('stage_tempo_plus'));
      verify(() => tempo.setTempo(86)).called(1);
      await tester.tap(key('stage_tempo_minus'));
      verify(() => tempo.setTempo(85)).called(1);
    });

    testWidgets('half and double build on a step before it reads back', (
      tester,
    ) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);
      await tester.tap(key('stage_tempo_plus'));
      await tester.tap(key('stage_tempo_half'));
      verify(() => tempo.setTempo(42.5)).called(1);
      await tester.tap(key('stage_tempo_minus'));
      verify(() => tempo.setTempo(41.5)).called(1);
      await tester.tap(key('stage_tempo_double'));
      verify(() => tempo.setTempo(83)).called(1);
    });

    testWidgets('a tempo refused with no reason says it did not change', (
      tester,
    ) async {
      when(() => tempo.setTempo(any()))
          .thenAnswer((_) async => EngineResult.invalid);
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);
      await tester.tap(key('stage_tempo_plus'));
      await tester.pump();
      expect(
        tester.widget<AppText>(key('stage_tempo_note')).data,
        'Tempo not changed',
      );
      await tester.pump(const Duration(seconds: 7));
    });

    testWidgets('a tempo too slow for the loops is refused on the line', (
      tester,
    ) async {
      when(() => tempo.setTempo(any()))
          .thenAnswer((_) async => EngineResult.capacity);
      seed(
        const LooperState(
          transport: manual,
          tracks: [Track()],
          tempoFollow: TempoFollowState.retimes,
        ),
      );
      await pump(tester);
      await open(tester);
      final size = tester.getSize(key('stage_tempo_panel'));

      await tester.tap(key('stage_tempo_half'));
      await tester.pump();
      const why = 'Too slow: the loops would be too long.';
      expect(tester.widget<AppText>(key('stage_tempo_note')).data, why);
      expect(tester.getSize(key('stage_tempo_panel')), size);
      // A refused step does not count towards the next.
      await tester.tap(key('stage_tempo_minus'));
      await tester.pump();
      await tester.tap(key('stage_tempo_minus'));
      verify(() => tempo.setTempo(83)).called(2);
      await tester.pump(const Duration(seconds: 7));
      expect(tester.widget<AppText>(key('stage_tempo_note')).data, isNot(why));
    });

    testWidgets('holding minus at a tempo the engine refuses asks once '
        '(SEG-146)', (tester) async {
      when(() => tempo.setTempo(any()))
          .thenAnswer((_) async => EngineResult.capacity);
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);
      final hold = await tester.startGesture(
        tester.getCenter(key('stage_tempo_minus')),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await hold.up();
      await tester.pump();
      verify(() => tempo.setTempo(any())).called(1);
      await tester.pump(const Duration(seconds: 7));
    });

    testWidgets('a step whose result never arrives stops standing in after '
        'a second', (tester) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);

      await tester.tap(key('stage_tempo_plus'));
      await tester.pump(const Duration(seconds: 2));
      await tester.tap(key('stage_tempo_plus'));
      verify(() => tempo.setTempo(85)).called(2);
    });

    testWidgets('a held step repeats, and its release adds none', (
      tester,
    ) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);

      final hold = await tester.startGesture(
        tester.getCenter(key('stage_tempo_plus')),
      );
      await tester.pump(const Duration(milliseconds: 399));
      verifyNever(() => tempo.setTempo(any()));
      await tester.pump(const Duration(milliseconds: 1));
      verify(() => tempo.setTempo(85)).called(1);
      await tester.pump(const Duration(milliseconds: 100));
      verify(() => tempo.setTempo(86)).called(1);
      await tester.pump(const Duration(milliseconds: 100));
      verify(() => tempo.setTempo(87)).called(1);
      await hold.up();
      await tester.pump(const Duration(seconds: 1));
      verifyNever(() => tempo.setTempo(any()));
    });

    testWidgets('a step from no tempo starts at 120', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await open(tester);
      expect(tester.widget<AppText>(key('stage_tempo_figure')).data, '—');

      await tester.tap(key('stage_tempo_plus'));
      verify(() => tempo.setTempo(121)).called(1);
    });

    testWidgets('the steps stop at 30 and 300', (tester) async {
      for (final (bpm, stopped) in [
        (300.0, 'stage_tempo_plus'),
        (30.0, 'stage_tempo_minus'),
      ]) {
        seed(
          LooperState(
            transport: TransportState(
              tempoBpm: bpm,
              tempoSource: TempoSource.manual,
            ),
            tracks: const [Track()],
          ),
        );
        await pump(tester);
        await open(tester);
        await tester.tap(key(stopped), warnIfMissed: false);
        verifyNever(() => tempo.setTempo(any()));
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets("Tap tempo, Count-in and Hear click make the Tempo tab's "
        'calls', (tester) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);

      await tester.tap(key('stage_tempo_tap'));
      verify(() => tempo.tapTempo()).called(1);
      await tester.tap(key('stage_count_in_2'));
      verify(() => tempo.setCountInBars(2)).called(1);
      await tester.tap(key('stage_click_playRec'));
      verify(() => tempo.setClickMode(ClickMode.playRec)).called(1);
      // The confirmed choices are the selected ones, named as on the tab.
      expect(
        tester.widget<StagePanelTap>(key('stage_count_in_1')).selected,
        isTrue,
      );
      expect(
        tester.widget<StagePanelTap>(key('stage_click_rec')).selected,
        isTrue,
      );
      for (final name in ['Off', 'Recording', 'First loop', 'Always']) {
        expect(
          find.descendant(
            of: key('stage_tempo_panel'),
            matching: find.text(name),
          ),
          findsWidgets,
        );
      }
    });

    for (final (name, looper, reason) in [
      (
        'no track follows the tempo',
        const LooperState(
          transport: manual,
          tempoFollow: TempoFollowState.noFollower,
          tracks: [Track()],
        ),
        'Locked: no track follows the tempo.',
      ),
      (
        'the loops have no bar grid',
        const LooperState(
          transport: manual,
          tempoFollow: TempoFollowState.noGrid,
          tracks: [Track()],
        ),
        'Locked: the loops have no bar grid.',
      ),
      (
        'a take is armed or recording',
        const LooperState(
          transport: manual,
          tempoFollow: TempoFollowState.busy,
          tracks: [Track()],
        ),
        'Locked while a take is armed or recording.',
      ),
    ]) {
      testWidgets('a tempo locked because $name is dimmed, says why, and a '
          'touch writes nothing', (tester) async {
        seed(looper);
        await pump(tester);
        await open(tester);

        for (final control in [
          'stage_tempo_minus',
          'stage_tempo_plus',
          'stage_tempo_tap',
          'stage_tempo_half',
          'stage_tempo_double',
          'stage_tempo_clear',
        ]) {
          expect(button(tester, control).onTap, isNull);
        }
        expect(find.text(reason), findsOneWidget);
        for (final control in [
          'stage_tempo_minus',
          'stage_tempo_plus',
          'stage_tempo_tap',
        ]) {
          await tester.tap(key(control), warnIfMissed: false);
        }
        final hold = await tester.startGesture(
          tester.getCenter(key('stage_tempo_plus')),
        );
        await tester.pump(const Duration(seconds: 1));
        await hold.up();
        verifyNever(() => tempo.setTempo(any()));
        verifyNever(() => tempo.tapTempo());
      });
    }

    for (final (name, transport, up, down) in [
      ('no tempo yet', const TransportState(), 121.0, 120.0),
      ('a tempo nothing used', manual, 85.0, 84.0),
    ]) {
      testWidgets('over loops recorded with no tempo, with $name, minus, plus '
          'and Tap tempo work', (tester) async {
        seed(
          LooperState(
            transport: transport,
            tracks: const [Track(state: TrackState.playing, lengthFrames: 100)],
          ),
        );
        await pump(tester);
        await open(tester);

        await tester.tap(key('stage_tempo_plus'));
        verify(() => tempo.setTempo(up)).called(1);
        await tester.tap(key('stage_tempo_minus'));
        verify(() => tempo.setTempo(down)).called(1);
        await tester.tap(key('stage_tempo_tap'));
        verify(() => tempo.tapTempo()).called(1);
        expect(find.text('Locked: the loops have no bar grid.'), findsNothing);
      });
    }

    testWidgets('a tempo a MIDI clock sets is locked, also before the clock '
        'arrives', (tester) async {
      for (final transport in const [
        TransportState(tempoBpm: 84, tempoSource: TempoSource.external),
        TransportState(
          tempoBpm: 84,
          tempoSource: TempoSource.manual,
          clock: ClockStatus(state: ClockState.waiting),
        ),
      ]) {
        seed(LooperState(transport: transport, tracks: const [Track()]));
        await pump(tester);
        await open(tester);

        expect(button(tester, 'stage_tempo_plus').onTap, isNull);
        await tester.tap(key('stage_tempo_plus'), warnIfMissed: false);
        verifyNever(() => tempo.setTempo(any()));
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('while recorded loops follow, the tempo stays live under '
        'the retime line', (tester) async {
      seed(
        const LooperState(
          transport: manual,
          tempoFollow: TempoFollowState.retimes,
          tracks: [Track()],
        ),
      );
      await pump(tester);
      await open(tester);

      expect(button(tester, 'stage_tempo_plus').onTap, isNotNull);
      final note = tester.widget<AppText>(key('stage_tempo_note'));
      expect(note.data, 'Changing the tempo retimes the recorded loops.');
      expect(note.style!.color, surface.warning);
      await tester.tap(key('stage_tempo_plus'));
      verify(() => tempo.setTempo(85)).called(1);
    });

    group('Clear', () {
      const refusal =
          'A recording or a count-in holds the tempo. Clear the tracks first.';

      testWidgets('clears the tempo and drops the step before it', (
        tester,
      ) async {
        when(tempo.clearTempo).thenAnswer((_) async => EngineResult.ok);
        seed(const LooperState(transport: manual, tracks: [Track()]));
        await pump(tester);
        await open(tester);
        expect(
          button(tester, 'stage_tempo_clear').semanticLabel,
          'Clear tempo',
        );

        await tester.tap(key('stage_tempo_plus'));
        verify(() => tempo.setTempo(85)).called(1);
        await tester.tap(key('stage_tempo_clear'));
        await tester.pump();
        verify(tempo.clearTempo).called(1);
        expect(key('stage_tempo_note'), findsNothing);
        await tester.tap(key('stage_tempo_plus'));
        verify(() => tempo.setTempo(85)).called(1);
      });

      testWidgets('is disabled with no tempo and under a MIDI clock', (
        tester,
      ) async {
        for (final transport in const [
          TransportState(),
          TransportState(tempoBpm: 84, tempoSource: TempoSource.external),
        ]) {
          seed(LooperState(transport: transport, tracks: const [Track()]));
          await pump(tester);
          await open(tester);
          expect(button(tester, 'stage_tempo_clear').onTap, isNull);
          await tester.pumpWidget(const SizedBox());
        }
      });

      testWidgets('refused, says why under the number until the next change, '
          'and the panel keeps its size', (tester) async {
        when(tempo.clearTempo).thenAnswer((_) async => EngineResult.notReady);
        seed(const LooperState(transport: manual, tracks: [Track()]));
        await pump(tester);
        await open(tester);
        final size = tester.getSize(key('stage_tempo_panel'));

        await tester.tap(key('stage_tempo_clear'));
        await tester.pump();
        expect(tester.widget<AppText>(key('stage_tempo_note')).data, refusal);
        expect(find.text(refusal), findsOneWidget);
        expect(tester.getSize(key('stage_tempo_panel')), size);

        await tester.tap(key('stage_tempo_plus'));
        await tester.pump();
        expect(key('stage_tempo_note'), findsNothing);

        await tester.tap(key('stage_tempo_clear'));
        await tester.pump();
        expect(key('stage_tempo_note'), findsOneWidget);
        await tester.pump(const Duration(seconds: 6));
        expect(key('stage_tempo_note'), findsNothing);
      });
    });

    testWidgets('with Start recording on Sound, Count-in says a count-in '
        'switches it to Pedal', (tester) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      seedTempo(
        const TempoState(
          soundStart: true,
          recordStartReady: true,
          clickModeReady: true,
        ),
      );
      await pump(tester);
      await open(tester);

      expect(key('stage_count_in_sound_note'), findsOneWidget);
      expect(
        find.text(
          'Start recording is set to Sound. Choosing a count-in switches it '
          'to Pedal.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('a capture locks Count-in and Hear click with the reason, '
        'and a touch writes nothing', (tester) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      seedTempo(
        const TempoState(
          countInBars: 1,
          recordStartReady: true,
          recordStartCaptureLocked: true,
          clickMode: ClickMode.rec,
          clickModeReady: true,
          clickModeCaptureLocked: true,
        ),
      );
      await pump(tester);
      await open(tester);

      expect(
        find.text('Recording start cannot change during capture.'),
        findsOneWidget,
      );
      expect(
        find.text('Finish recording to change Hear click.'),
        findsOneWidget,
      );
      await tester.tap(key('stage_count_in_2'), warnIfMissed: false);
      await tester.tap(key('stage_click_off'), warnIfMissed: false);
      verifyNever(() => tempo.setCountInBars(any()));
      verifyNever(() => tempo.setClickMode(any()));
    });

    testWidgets('another opener on the band closes it first: one panel or '
        'menu over the stage at a time (SEG-232)', (tester) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);
      expect(key('stage_tempo_panel'), findsOneWidget);

      // The band stays live under the panel; its menu replaces the panel.
      await tester.tap(key('stage_menu_button'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(key('stage_tempo_panel'), findsNothing);
      expect(key('stage_menu'), findsOneWidget);

      // The tempo replaces the menu.
      await open(tester);
      expect(key('stage_menu'), findsNothing);
      expect(key('stage_tempo_panel'), findsOneWidget);

      // The backing panel (its pill, or the menu's card) replaces it too.
      StageBackingPanelHost.show();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(key('stage_tempo_panel'), findsNothing);
      expect(key('stage_backing_panel'), findsOneWidget);

      // The tempo panel opened from elsewhere replaces the backing's.
      StageTempoPanelHost.show();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(key('stage_backing_panel'), findsNothing);
      expect(key('stage_tempo_panel'), findsOneWidget);
    });

    for (final (name, open, panel) in [
      ('tempo', openTempoPanel, 'stage_tempo_panel'),
      ('backing', openBackingPanel, 'stage_backing_panel'),
    ]) {
      testWidgets('the $name panel opens over Speed, on its band', (
        tester,
      ) async {
        control.setMode(InteractionMode.speed);
        seed(const LooperState(transport: manual, tracks: [Track()]));
        await pump(tester);
        open();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(control.state.mode, InteractionMode.speed);
        expect(key(panel), findsOneWidget);
      });
    }

    testWidgets('a second tap on the tempo closes it, with its motion, and '
        'it opens and closes again after (SEG-232)', (tester) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);

      await tester.tap(key('stage_band_bpm'));
      await tester.pump();
      expect(key('stage_tempo_panel'), findsOneWidget, reason: 'closing');
      await tester.pump(const Duration(milliseconds: 150));
      expect(key('stage_tempo_panel'), findsNothing);

      await open(tester);
      expect(key('stage_tempo_panel'), findsOneWidget);
      await tester.tap(key('stage_tempo_done'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(key('stage_tempo_panel'), findsNothing);
    });

    testWidgets('Done closes it', (tester) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);

      await tester.tap(key('stage_tempo_done'));
      await tester.pump();
      // It closes in 120 ms.
      expect(key('stage_tempo_panel'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 150));
      expect(key('stage_tempo_panel'), findsNothing);
      // And it opens again.
      await open(tester);
      expect(key('stage_tempo_panel'), findsOneWidget);
    });

    testWidgets('a tap on the scrim closes it, and reaches nothing under it', (
      tester,
    ) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      final pushed = <Route<dynamic>>[];
      await pump(tester, navigatorObservers: [_PushObserver(pushed.add)]);
      pushed.clear();
      await open(tester);

      // The track run is under the scrim.
      await tester.tapAt(tester.getCenter(key('stage_track_run')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(key('stage_tempo_panel'), findsNothing);
      expect(pushed, isEmpty);
    });

    testWidgets('a push or Escape with a ? bubble open closes only the bubble '
        '(SEG-290)', (tester) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);
      final l10n = tester.element(key('stage_tempo_panel')).l10n;
      Future<void> push() async => Actions.invoke(
        FocusManager.instance.primaryFocus!.context!,
        const StageEncoderPressIntent(),
      );

      for (final close in [
        push,
        () => tester.sendKeyEvent(LogicalKeyboardKey.escape),
      ]) {
        await tester.tap(key('explain_${l10n.loopTempoHearClick}'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(key('explain_bubble'), findsOneWidget);
        await close();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
        expect(key('explain_bubble'), findsNothing);
        expect(key('stage_tempo_panel'), findsOneWidget);
      }
      // The next push is the panel's again: nothing is chosen, so it closes.
      await push();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(key('stage_tempo_panel'), findsNothing);
    });

    testWidgets('Escape closes it', (tester) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(key('stage_tempo_panel'), findsNothing);
      // The stage has the keys again: M changes its mode.
      final before = control.state.mode;
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      expect(control.state.mode, isNot(before));
    });

    testWidgets("the stage's shortcuts do not run under it", (tester) async {
      seed(
        const LooperState(
          transport: manual,
          tracks: [
            Track(state: TrackState.stopped, lengthFrames: 100),
            Track(channel: 1),
          ],
        ),
      );
      await pump(tester);
      await open(tester);
      final mode = control.state.mode;

      for (final shortcut in [
        LogicalKeyboardKey.keyC,
        LogicalKeyboardKey.keyM,
        LogicalKeyboardKey.space,
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.keyR,
        LogicalKeyboardKey.keyU,
      ]) {
        await tester.sendKeyEvent(shortcut);
      }
      await tester.pump();
      verifyNever(() => repository.clearAll(any()));
      verifyNever(() => bloc.add(const LooperPlayAllPressed()));
      verifyNever(() => bloc.add(const LooperRecordPressed(0)));
      verifyNever(() => bloc.add(const LooperUndoPressed(0)));
      expect(control.state.mode, mode);
      expect(control.state.cursor, 0);
      expect(key('stage_tempo_panel'), findsOneWidget);
    });

    testWidgets('Enter takes the focused choice', (tester) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);

      focusOf(tester, 'stage_count_in_2').requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      verify(() => tempo.setCountInBars(2)).called(1);
    });

    testWidgets('a hold that slides off the button leaves the next press of '
        'the encoder whole', (tester) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);

      final plus = tester.getCenter(key('stage_tempo_plus'));
      final hold = await tester.startGesture(plus);
      await tester.pump(const Duration(milliseconds: 400));
      verify(() => tempo.setTempo(85)).called(1);
      // Off the button, past the tap's slop: the release makes no tap.
      await hold.moveBy(const Offset(0, -200));
      await hold.up();
      // Past the second the last step stands in for the live tempo.
      await tester.pump(const Duration(seconds: 2));
      verifyNever(() => tempo.setTempo(any()));

      // The encoder's press is an ActivateIntent on the focused control.
      final node = focusOf(tester, 'stage_tempo_plus');
      Actions.invoke(node.context!, const ActivateIntent());
      verify(() => tempo.setTempo(85)).called(1);
    });

    testWidgets('the panel stays with the band while a foot mode takes the '
        'columns', (tester) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);

      control.setMode(InteractionMode.mixer);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(key('stage_tempo_panel'), findsOneWidget);
    });
  });

  testWidgets('tapping a tile only selects that channel in record mode', (
    tester,
  ) async {
    seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
    await pump(tester);

    await tester.tap(find.byKey(const Key('tracks_tile_1')));
    // Record/Play operates the selected track; the tap arms it, never records.
    verifyNever(() => bloc.add(const LooperRecordPressed(1)));
    expect(control.state.cursor, 1);
  });

  for (final (bypassed, spoken) in [
    (false, 'Transposed +2 semitones'),
    (true, 'Transpose +2 semitones, bypassed'),
  ]) {
    testWidgets("a transposed track wears its pitch in its loop's corner and "
        'says so (bypassed: $bypassed)', (tester) async {
      seed(
        LooperState(
          transposeBypass: bypassed,
          tracks: [
            Track(
              state: TrackState.playing,
              lengthFrames: 48000,
              transpose: (stored: 2, effective: bypassed ? 0 : 2),
            ),
            const Track(
              channel: 1,
              state: TrackState.playing,
              lengthFrames: 48000,
            ),
          ],
        ),
      );
      await pump(tester);
      final tile = find.byKey(const Key('tracks_tile_0'));
      expect(
        tester.getRect(find.byKey(const Key('tracks_transpose_0'))).bottomLeft,
        tester.getRect(tile).bottomLeft + const Offset(12, -12),
      );
      expect(find.byKey(const Key('tracks_transpose_1')), findsNothing);
      expect(tester.getSemantics(tile).label, contains(spoken));
    });
  }

  group('the FX chip', () {
    final rig = LooperState(
      tracks: [
        const Track(),
        Track(
          channel: 1,
          effects: [BuiltInEffect(type: TrackEffectType.drive, slotId: 'd')],
        ),
      ],
    );
    final open = find.byKey(const Key('tracks_fx_open_1'));

    StageEditState edits(WidgetTester tester) =>
        tester.element(find.byType(TracksView)).read<StageEditCubit>().state;

    testWidgets("opens its track's effects from 64 px round it, and leaves "
        'the tile and the selection alone', (tester) async {
      seed(rig);
      await pump(tester);
      final touch = tester.getRect(open);
      final chip = tester.getRect(find.byKey(const Key('tracks_fx_1')));
      expect(chip.size, const Size(56, 44));
      expect(touch.size, const Size(68, 64));
      expect(touch.center, chip.center);
      expect(
        touch.overlaps(tester.getRect(find.byKey(const Key('tracks_tile_1')))),
        isFalse,
      );
      expect(find.byKey(const Key('tracks_fx_open_0')), findsNothing);
      expect(
        tester.getSemantics(open),
        isSemantics(label: 'TRACK 2, Track effects active', isButton: true),
      );

      // The corner of the touch area, outside the drawn chip.
      await tester.tapAt(touch.topLeft + const Offset(2, 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(edits(tester).destination, const FxDestination.recordedTrack(1));
      expect(find.byKey(const Key('edit_panel')), findsOneWidget);
      expect(control.state.cursor, 0);
    });

    testWidgets('keeps its touch area centred on it, clear of the tile, when '
        'the name makes the row taller', (tester) async {
      final heights = <double>{};
      seed(rig);
      // Past 1.4 the band's two tempo lines outgrow its 110 px.
      for (final scale in [1.0, 1.2, 1.4]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await pump(tester);
        final touch = tester.getRect(open);
        heights.add(
          tester.getSize(find.byKey(const Key('tracks_name_1'))).height,
        );
        expect(touch.size, const Size(68, 64));
        expect(
          touch.center,
          tester.getCenter(find.byKey(const Key('tracks_fx_1'))),
        );
        expect(
          touch.overlaps(
            tester.getRect(find.byKey(const Key('tracks_tile_1'))),
          ),
          isFalse,
        );
      }
      expect(heights, hasLength(3));
    });

    testWidgets('does nothing while the stage is locked', (tester) async {
      seed(rig);
      await pump(tester);
      await tester.tap(find.byKey(const Key('stage_lock')));
      await tester.pump();
      await tester.tapAt(tester.getCenter(open));
      await tester.pump(const Duration(milliseconds: 400));
      expect(edits(tester).open, isFalse);
      // The unlock hint's timer.
      await tester.pump(const Duration(seconds: 5));
    });
  });

  testWidgets('FX mode draws the FX face instead of the track tiles', (
    tester,
  ) async {
    control.setMode(InteractionMode.fx);
    seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
    await pump(tester);

    // The pen's pedal-map face (10/03) replaces the stage; no tile is drawn
    // to tap (#1229).
    expect(find.byKey(const Key('foot_fx_view')), findsOneWidget);
    expect(find.byKey(const Key('tracks_tile_1')), findsNothing);
  });

  testWidgets('a refused FX stomp says why, once (#1229)', (tester) async {
    seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
    await control.setGlobalBindings(
      PedalBindingSet([
        PedalBinding(
          key: const PedalBindingKey(button: PedalButton.clear),
          target: const FxChainTarget(FxAddress(stage: FxStage.input, index: 9))
              .canonicalString(),
        ),
      ]),
    );
    control.setMode(InteractionMode.fx);
    await pump(tester);
    control.activateFootFxPedal(PedalButton.clear);
    await tester.pumpAndSettle();
    expect(
      said.titles,
      contains("This pedal's effect is no longer available. Reassign it."),
    );
    expect(control.state.footFxFailure, 1);
    notices.clear(AppNoticeId.footFxFailure);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('the number keys toggle FX chains in FX mode', (tester) async {
    control.setMode(InteractionMode.fx);
    seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
    await pump(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.pump();

    verify(() => repository.setTrackChainEnabled(channel: 1, enabled: false))
        .called(1);
    verifyNever(() => bloc.add(const LooperMuteToggled(1)));
    expect(control.state.cursor, 1); // the digit still selects
  });

  testWidgets('a number key on a chain held off for room is refused with '
      'why', (tester) async {
    const address = FxAddress(stage: FxStage.track, index: 1);
    registerFallbackValue(address);
    when(() => repository.fxChainHeld(address)).thenReturn(true);
    when(() => repository.fxHeldChainFits(address)).thenReturn(false);
    when(() => repository.trackChainEnabled(any())).thenReturn(true);
    when(() => repository.setTrackChainEnabled(channel: 1, enabled: true))
        .thenReturn(EngineResult.capacity);
    control.setMode(InteractionMode.fx);
    seed(
      LooperState(
        tracks: const [Track(), Track(channel: 1)],
        fxHeld: {address},
      ),
    );
    await pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.pump();
    expect(said.titles, contains('No processing left to turn this on'));
    verifyNever(
      () => repository.setTrackChainEnabled(channel: 1, enabled: false),
    );
    notices.clear(AppNoticeId.footFxFailure);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a chain switch refused for room says so outside FX mode, where '
      'a MIDI toggle can ask for it', (tester) async {
    const address = FxAddress(stage: FxStage.track, index: 1);
    registerFallbackValue(address);
    when(() => repository.fxChainHeld(address)).thenReturn(true);
    when(() => repository.fxHeldChainFits(address)).thenReturn(false);
    when(() => repository.trackChainEnabled(any())).thenReturn(true);
    when(() => repository.setTrackChainEnabled(channel: 1, enabled: true))
        .thenReturn(EngineResult.capacity);
    seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
    await pump(tester);
    expect(control.state.mode, isNot(InteractionMode.fx));
    control.toggleTrackChain(1);
    await tester.pump();
    expect(said.titles, contains('No processing left to turn this on'));
    notices.clear(AppNoticeId.footFxFailure);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a number key runs its track switch binding in FX mode, bank '
      'B on 5 to 8 (#1229 review L2)', (tester) async {
    seed(
      const LooperState(
        tracks: [
          Track(),
          Track(channel: 1),
          Track(channel: 2),
          Track(channel: 3),
          Track(channel: 4),
          Track(channel: 5),
        ],
      ),
    );
    // Track switch 2 on bank B is bound to an input that is gone: running
    // it is refused with the face's notice, which is how the test sees it.
    await control.setGlobalBindings(
      PedalBindingSet([
        PedalBinding(
          key: const PedalBindingKey(button: PedalButton.track2, bank: 1),
          target: const FxChainTarget(FxAddress(stage: FxStage.input, index: 9))
              .canonicalString(),
        ),
      ]),
    );
    control.setMode(InteractionMode.fx);
    await pump(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.digit6);
    await tester.pumpAndSettle();
    expect(control.state.footFxFailure, 1);
    verifyNever(
      () => repository.setTrackChainEnabled(
        channel: 5,
        enabled: any(named: 'enabled'),
      ),
    );
    expect(control.state.cursor, 5);
    // Switch 2 on bank A is unbound: its key toggles the track's own chain.
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.pump();
    verify(() => repository.setTrackChainEnabled(channel: 1, enabled: false))
        .called(1);
    expect(control.state.footFxFailure, 1);
    notices.clear(AppNoticeId.footFxFailure);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets("on FX mode's Inputs the number keys are the four track pedals "
      'and B turns the page of inputs (SEG-298)', (tester) async {
    seed(
      const LooperState(
        status: EngineStatus(
          isConnected: true,
          devicePresent: true,
          inputChannels: 6,
        ),
        tracks: [Track(), Track(channel: 1)],
      ),
    );
    // Track switch 1 is bound to an input that is gone: running it is refused
    // with the face's notice, which is how the test sees it.
    await control.setGlobalBindings(
      PedalBindingSet([
        PedalBinding(
          key: const PedalBindingKey(button: PedalButton.track1, bank: 0),
          target: const FxChainTarget(FxAddress(stage: FxStage.input, index: 9))
              .canonicalString(),
        ),
      ]),
    );
    control
      ..setMode(InteractionMode.fx)
      ..switchFootFxDomain();
    await pump(tester);

    // Input 2 has no effects, and there is no fifth pedal.
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit5);
    await tester.pump();
    expect(control.state.footFxFailure, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.pump();
    expect(control.state.footFxFailure, 1);
    verifyNever(
      () => repository.setTrackChainEnabled(
        channel: any(named: 'channel'),
        enabled: any(named: 'enabled'),
      ),
    );
    expect(control.state.cursor, 0);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.pump();
    expect(control.state.footFx.page, 1);
    expect(control.state.activeBank, 0);
    notices.clear(AppNoticeId.footFxFailure);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('M cycles the mode chip through every mode, announcing each '
      'landed one', (tester) async {
    // Assert the DELIVERED announcement text, not the getter: a getter-only
    // assertion passes even when two ARB keys collide and the string that
    // actually ships is some other surface's copy.
    final announcements = <String>[];
    tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler(
      SystemChannels.accessibility,
      (message) async {
        final data = message! as Map<dynamic, dynamic>;
        if (data['type'] == 'announce') {
          announcements.add(
            (data['data'] as Map<dynamic, dynamic>)['message'] as String,
          );
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler(
        SystemChannels.accessibility,
        null,
      ),
    );

    seed(const LooperState(tracks: [Track()]));
    await pump(tester);

    Future<void> cycle() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.pump();
    }

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    await cycle();
    expect(control.state.mode, InteractionMode.mute);
    await cycle();
    expect(control.state.mode, InteractionMode.fx);
    expect(announcements, contains(l10n.a11yModeFx));
    expect(l10n.a11yModeFx, 'FX mode');
    await cycle();
    expect(control.state.mode, InteractionMode.custom);
    expect(announcements, contains(l10n.a11yModeCustom));
    expect(l10n.a11yModeCustom, 'Custom controls');
    await cycle();
    expect(control.state.mode, InteractionMode.record);
    expect(announcements, contains(l10n.plateStateRecord));
  });

  testWidgets('an FX-chain key toggle announces the chain state', (
    tester,
  ) async {
    final announcements = <String>[];
    tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler(
      SystemChannels.accessibility,
      (message) async {
        final data = message! as Map<dynamic, dynamic>;
        if (data['type'] == 'announce') {
          announcements.add(
            (data['data'] as Map<dynamic, dynamic>)['message'] as String,
          );
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler(
        SystemChannels.accessibility,
        null,
      ),
    );

    control.setMode(InteractionMode.fx);
    seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
    await pump(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.pump();

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(announcements, contains(l10n.a11yTrackFxChainOff));
    // Pinned literally: these keys once collided with the FX editor's own
    // chain-power strings, and the getter silently resolved to those.
    expect(l10n.a11yTrackFxChainOff, 'Track FX chain off');
    expect(l10n.a11yTrackFxChainOn, 'Track FX chain on');
  });

  group('a track column is a live view of the bloc', () {
    // These pump a TrackColumn DIRECTLY, so the track it is handed and the
    // track the bloc holds can be made to differ on purpose.
    Future<void> pumpColumn(
      WidgetTester tester, {
      required Track track,
      required String name,
      required InteractionMode mode,
      Track? liveTrack,
      bool selected = false,
    }) {
      // [track] is seeded as the bloc's OWN track for its channel, not just
      // handed to the widget. A column is a live view: its meter reads the
      // level for `track.channel` out of the ambient bloc (see
      // `TrackColumn.track`), so a harness that let the two disagree would
      // make every meter assertion here true for the wrong reason.
      // [liveTrack] exists only to break that on purpose.
      seed(LooperState(tracks: [liveTrack ?? track]));
      return tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.neon,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MultiRepositoryProvider(
            providers: [
              RepositoryProvider<InstrumentRepository>.value(
                value: instruments,
              ),
              RepositoryProvider<MidiDeviceRepository>.value(value: midi),

              RepositoryProvider<LooperRepository>.value(value: repository),
            ],
            child: MultiBlocProvider(
              providers: [
                BlocProvider<LooperBloc>.value(value: bloc),
                BlocProvider<TracksCubit>.value(value: tracks),
                BlocProvider<AppearanceCubit>.value(value: appearance),
                BlocProvider<ControlCubit>.value(value: control),
              ],
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    // The boards' column.
                    width: 456,
                    height: 936,
                    child: TrackColumn(
                      track: track,
                      name: name,
                      selected: selected,
                      mode: mode,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    group('what the meter follows (#1936, #1955)', () {
      MeterSource source(WidgetTester tester) =>
          tester.widget<TrackPeakMeter>(find.byType(TrackPeakMeter)).source;

      Future<void> pumpState(
        WidgetTester tester,
        TrackState state, {
        bool selected = false,
        bool pending = false,
      }) => pumpColumn(
        tester,
        track: Track(
          state: state,
          lengthFrames: state == TrackState.empty ? 0 : 48000,
          pending: pending,
          lanes: const [Lane(inputChannel: 0)],
        ),
        name: 'Track 1',
        mode: InteractionMode.record,
        selected: selected,
      );

      testWidgets('on the selected empty track', (tester) async {
        await pumpState(tester, TrackState.empty, selected: true);
        expect(source(tester), MeterSource.input);
      });

      testWidgets('on an empty track with a record arm waiting', (
        tester,
      ) async {
        await pumpState(tester, TrackState.empty, pending: true);
        expect(source(tester), MeterSource.input);
      });

      testWidgets("a recording take's bars slot counts the take", (
        tester,
      ) async {
        await pumpState(tester, TrackState.recording, selected: true);
        expect(find.byKey(const Key('tracks_capture_0')), findsOneWidget);
        expect(find.byKey(const Key('tracks_bars_0')), findsNothing);

        await pumpState(tester, TrackState.playing, selected: true);
        expect(find.byKey(const Key('tracks_capture_0')), findsNothing);
        expect(find.byKey(const Key('tracks_bars_0')), findsOneWidget);
      });

      testWidgets('not on another empty track', (tester) async {
        await pumpState(tester, TrackState.empty);
        expect(source(tester), MeterSource.playback);
      });

      testWidgets('the input while recording', (tester) async {
        await pumpState(tester, TrackState.recording);
        expect(source(tester), MeterSource.input);
      });

      testWidgets('the loop and the input together while overdubbing', (
        tester,
      ) async {
        await pumpState(tester, TrackState.overdubbing);
        expect(source(tester), MeterSource.both);
      });

      testWidgets('not while playing or stopped, selected or not', (
        tester,
      ) async {
        await pumpState(tester, TrackState.playing, selected: true);
        expect(source(tester), MeterSource.playback);
        await pumpState(tester, TrackState.stopped, selected: true);
        expect(source(tester), MeterSource.playback);
      });

      testWidgets('draws the input in the record colour while recording', (
        tester,
      ) async {
        setLevels(const MeterLevels(tracks: [TrackLevels(input: 0.5)]));
        await pumpState(tester, TrackState.recording);
        final bar = tester.widget<PeakMeterBar>(find.byType(PeakMeterBar));
        expect(bar.peak, closeTo(0.5, 0.01));
        final recording = AppTheme.neon
            .extension<LooperTheme>()!
            .stageMeterGradient(LooperMeterState.recording);
        expect(bar.color, recording.top);
        expect(bar.bottomColor, recording.bottom);
      });
    });

    testWidgets('a value-equal Track from an EARLIER poll is accepted', (
      tester,
    ) async {
      // The slot above a column rebuilds only when its track changes, so it
      // keeps passing the projection from whichever poll last changed it,
      // while `_project` builds a fresh `lanes` list literal every poll. The
      // guard therefore has to be Equatable-deep — a shallow compare of the
      // prop lists calls two value-equal projections different and
      // red-screens the stage on the next theme rebuild.
      // `List.of`, not a literal: a const literal would be canonicalised into
      // the same instance both times and make this test vacuous, which is
      // exactly what the analyzer would rather have here.
      Track projected() => Track(
        lanes: List.of(const [Lane(inputChannel: 0)]),
        effects: List.of([BuiltInEffect(type: TrackEffectType.drive)]),
      );

      await pumpColumn(
        tester,
        name: 'DRUMS',
        mode: InteractionMode.record,
        track: projected(),
        // Same facts, new lists: what the rig looks like one poll later.
        liveTrack: projected(),
      );

      expect(tester.takeException(), isNull);
    });

    testWidgets('a channel the bloc does not hold trips the live-view assert', (
      tester,
    ) async {
      // A snapshot surface — a saved 8-channel session on a 2-channel rig —
      // would otherwise draw a permanently flat meter per missing channel,
      // silently, in debug and release alike.
      await pumpColumn(
        tester,
        name: 'GUITAR',
        mode: InteractionMode.record,
        track: const Track(channel: 5),
        liveTrack: const Track(),
      );

      expect(tester.takeException(), isA<AssertionError>());
    });

    testWidgets('a Track the bloc does not hold trips the live-view assert', (
      tester,
    ) async {
      // The rule the doc on `TrackColumn.track` states, enforced instead of
      // asked for: the meter reads its level out of the ambient bloc by
      // channel, so a column handed a track that bloc does not hold draws one
      // track's facts under another's level — and renders perfectly while
      // doing it. Nothing on screen, and no screenshot, would show it.
      await pumpColumn(
        tester,
        name: 'GUITAR',
        mode: InteractionMode.record,
        track: const Track(muted: true),
        liveTrack: const Track(),
      );

      expect(tester.takeException(), isA<AssertionError>());
    });
  });

  testWidgets('a long press on a track does not stop it', (tester) async {
    seed(const LooperState(tracks: [Track()]));
    await pump(tester);

    await tester.longPress(find.byKey(const Key('tracks_tile_0')));
    verifyNever(() => bloc.add(const LooperStopPressed(0)));
  });

  testWidgets('shows one bank of four and switches A/B', (tester) async {
    seed(LooperState(tracks: [for (var i = 0; i < 8; i++) Track(channel: i)]));
    await pump(tester);

    // Bank A shows channels 0-3 only.
    expect(find.byKey(const Key('tracks_tile_0')), findsOneWidget);
    expect(find.byKey(const Key('tracks_tile_3')), findsOneWidget);
    expect(find.byKey(const Key('tracks_tile_4')), findsNothing);

    // Bank B -> channels 4-7. The stage bank pair is a readout (the feet
    // switch banks), so drive the cubit rather than tapping it.
    control.browseBank(1);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tracks_tile_4')), findsOneWidget);
    expect(find.byKey(const Key('tracks_tile_7')), findsOneWidget);
    expect(find.byKey(const Key('tracks_tile_0')), findsNothing);
  });

  group('queued cue', () {
    LooperState counting({
      GridDivision quantize = GridDivision.bar,
      int beat = 1,
      int loopBeats = 8,
    }) => LooperState(
      transport: TransportState(
        tempoSource: TempoSource.manual,
        tempoBpm: 120,
        masterLengthFrames: 96000,
        loopBeats: loopBeats,
        primaryTrack: 0,
        currentBeat: beat,
        quantizeDiv: quantize,
      ),
      status: const EngineStatus(sampleRate: 48000),
      tracks: const [
        Track(state: TrackState.playing, lengthFrames: 96000),
        Track(channel: 1, pending: true),
      ],
    );

    testWidgets('names the beats left to the next bar (TrackMeter)', (
      tester,
    ) async {
      seed(counting());
      await pump(tester);
      expect(find.text('Record'), findsOneWidget);
      expect(find.text('starts in 3 beats'), findsOneWidget);
    });

    testWidgets('a short last bar ends at the loop start', (tester) async {
      // 7 beats in 4/4, at the second bar's first beat: 3 are left, not 4.
      when(() => repository.playhead).thenReturn(const Playhead(loop: 4 / 7));
      seed(counting(beat: 0, loopBeats: 7));
      await pump(tester);
      expect(find.text('starts in 3 beats'), findsOneWidget);
    });

    testWidgets('a whole bar before a short one counts to its own end', (
      tester,
    ) async {
      when(() => repository.playhead).thenReturn(const Playhead(loop: 1 / 7));
      seed(counting(loopBeats: 7));
      await pump(tester);
      expect(find.text('starts in 3 beats'), findsOneWidget);
    });

    testWidgets('names the beats left to the loop start', (tester) async {
      when(() => repository.playhead).thenReturn(const Playhead(loop: 0.75));
      seed(counting(quantize: GridDivision.off));
      await pump(tester);
      expect(find.text('starts in 2 beats'), findsOneWidget);
    });

    /// Track 1 waits to start or stop beside the primary (SEG-201).
    LooperState waiting(TrackState state, TrackWait wait) => LooperState(
      transport: const TransportState(
        tempoSource: TempoSource.manual,
        tempoBpm: 120,
        masterLengthFrames: 96000,
        loopBeats: 8,
        primaryTrack: 0,
      ),
      status: const EngineStatus(sampleRate: 48000),
      tracks: [
        const Track(state: TrackState.playing, lengthFrames: 96000),
        Track(channel: 1, state: state, lengthFrames: 96000, wait: wait),
      ],
    );

    testWidgets('a track waiting to start reads Play and counts to the '
        'loop start', (tester) async {
      when(() => repository.playhead).thenReturn(const Playhead(loop: 0.75));
      seed(waiting(TrackState.stopped, TrackWait.start));
      await pump(tester);
      final cue = find.byKey(const Key('tracks_queued_1'));
      expect(
        find.descendant(of: cue, matching: find.text('Play')),
        findsOneWidget,
      );
      expect(find.text('starts in 2 beats'), findsOneWidget);
    });

    testWidgets('a track waiting for its end reads Stop and counts to it', (
      tester,
    ) async {
      when(() => repository.beatsToPassEnd(1)).thenReturn(3);
      seed(waiting(TrackState.playing, TrackWait.end));
      await pump(tester);
      final cue = find.byKey(const Key('tracks_queued_1'));
      expect(
        find.descendant(of: cue, matching: find.text('Stop')),
        findsOneWidget,
      );
      expect(find.text('stops in 3 beats'), findsOneWidget);
    });

    testWidgets('a track fading to its stop says so', (tester) async {
      seed(waiting(TrackState.playing, TrackWait.fade));
      await pump(tester);
      expect(find.text('Fading out'), findsOneWidget);
    });

    double wordOpacity(WidgetTester tester) => tester
        .widget<Opacity>(
          find.descendant(
            of: find.byType(QueuedBlink),
            matching: find.byType(Opacity),
          ),
        )
        .opacity;

    testWidgets('the action blinks on the beat: on for its first half, a '
        'quarter for its second', (tester) async {
      seed(counting());
      await pump(tester);
      // 120 BPM: a 500 ms beat. The pump left the blink part way in.
      final start = wordOpacity(tester);
      await tester.pump(const Duration(milliseconds: 250));
      expect({start, wordOpacity(tester)}, {1.0, QueuedBlink.offOpacity});
    });

    testWidgets('holds still with reduced motion', (tester) async {
      // Setup › Appearance › Motion › Reduced reaches the stage as the
      // platform's reduce-motion flag does: MediaQuery.disableAnimations.
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      seed(counting());
      await pump(tester);
      for (var i = 0; i < 4; i++) {
        expect(wordOpacity(tester), 1);
        await tester.pump(const Duration(milliseconds: 130));
      }
    });

    testWidgets('a waiting Song section reads Play · Loop start (#1077)', (
      tester,
    ) async {
      seed(
        const LooperState(
          transport: TransportState(
            looperMode: LooperMode.song,
            songQueuedTrack: 1,
            songQueueProgress: 0.4,
          ),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 1000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 1000),
          ],
        ),
      );
      await pump(tester);

      expect(find.byKey(const Key('tracks_queued_1')), findsOneWidget);
      expect(find.byKey(const Key('tracks_queued_0')), findsNothing);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Loop start'), findsOneWidget);
    });

    testWidgets('a section waiting to record reads Record · Loop start '
        '(#1323)', (tester) async {
      seed(
        const LooperState(
          transport: TransportState(
            looperMode: LooperMode.song,
            songQueuedTrack: 2,
            songQueueProgress: 0.4,
            songQueueRecord: true,
          ),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 1000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 1000),
            Track(
              channel: 2,
              pending: true,
              pendingTrigger: ArmTrigger.handoff,
            ),
          ],
        ),
      );
      await pump(tester);

      expect(find.byKey(const Key('tracks_queued_2')), findsOneWidget);
      expect(find.text('Record'), findsOneWidget);
      expect(find.text('Loop start'), findsOneWidget);
    });

    testWidgets('a stopped section waiting to record reads Overdub (#1323)', (
      tester,
    ) async {
      seed(
        const LooperState(
          transport: TransportState(
            looperMode: LooperMode.band,
            songQueuedTrack: 1,
            songQueueRecord: true,
          ),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 1000),
            Track(
              channel: 1,
              state: TrackState.stopped,
              lengthFrames: 1000,
              pending: true,
              pendingTrigger: ArmTrigger.handoff,
            ),
          ],
        ),
      );
      await pump(tester);

      expect(find.byKey(const Key('tracks_queued_1')), findsOneWidget);
      expect(find.text('Overdub'), findsOneWidget);
      expect(find.text('Loop start'), findsOneWidget);
    });

    testWidgets('the cue of a track that waits to start takes the place of its '
        'stopped mark (SEG-201)', (tester) async {
      const stopped = Track(
        channel: 1,
        state: TrackState.stopped,
        lengthFrames: 1000,
      );
      const playing = Track(state: TrackState.playing, lengthFrames: 1000);
      seed(const LooperState(tracks: [playing, stopped]));
      await pump(tester);
      expect(find.byKey(const Key('tracks_stopped_1')), findsOneWidget);
      expect(find.byKey(const Key('tracks_queued_1')), findsNothing);

      seed(
        const LooperState(
          tracks: [
            playing,
            Track(
              channel: 1,
              state: TrackState.stopped,
              lengthFrames: 1000,
              wait: TrackWait.start,
            ),
          ],
        ),
      );
      await tester.pumpWidget(const SizedBox());
      await pump(tester);
      expect(find.byKey(const Key('tracks_stopped_1')), findsNothing);
      expect(find.byKey(const Key('tracks_queued_1')), findsOneWidget);
    });

    testWidgets('outside Song the engine queue shows no cue', (tester) async {
      seed(
        const LooperState(
          transport: TransportState(songQueuedTrack: 1),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 1000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 1000),
          ],
        ),
      );
      await pump(tester);

      expect(find.byKey(const Key('tracks_queued_1')), findsNothing);
    });

    testWidgets('a pending arm on an empty track reads Record · Loop start', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track(pending: true)]));
      await pump(tester);

      expect(find.byKey(const Key('tracks_queued_0')), findsOneWidget);
      expect(find.text('Record'), findsOneWidget);
      expect(find.text('Loop start'), findsOneWidget);
    });

    testWidgets('a pending arm on a recorded track reads Overdub, and names '
        'the quantize grid', (tester) async {
      seed(
        const LooperState(
          transport: TransportState(quantizeDiv: GridDivision.bar),
          tracks: [
            Track(
              state: TrackState.playing,
              lengthFrames: 1000,
              pending: true,
              pendingTrigger: ArmTrigger.grid,
            ),
          ],
        ),
      );
      await pump(tester);

      expect(find.text('Overdub'), findsOneWidget);
      expect(find.text('Next bar'), findsOneWidget);
    });

    testWidgets("a Sound start arm names the signal, from the engine's own "
        'trigger — not the settings', (tester) async {
      // No RecordOptionsCubit is provided here at all: the boundary is a
      // fact the engine publishes with the arm.
      seed(
        const LooperState(
          transport: TransportState(quantizeDiv: GridDivision.bar),
          tracks: [Track(pending: true, pendingTrigger: ArmTrigger.sound)],
        ),
      );
      await pump(tester);

      expect(find.text('Record'), findsOneWidget);
      expect(find.text('Sound'), findsOneWidget);
      expect(find.text('Next bar'), findsNothing);
    });

    testWidgets('a Record waiting for the MIDI clock says so, and then waits '
        'for its Play', (tester) async {
      for (final (state, words) in const [
        (ClockState.waiting, 'Waiting for clock'),
        (ClockState.lost, 'Waiting for clock'),
        (ClockState.synced, 'Waiting for Play'),
      ]) {
        seed(
          LooperState(
            transport: TransportState(clock: ClockStatus(state: state)),
            tracks: const [
              Track(pending: true, pendingTrigger: ArmTrigger.clock),
            ],
          ),
        );
        await pump(tester);
        expect(
          find.descendant(
            of: find.byKey(const Key('tracks_queued_0')),
            matching: find.text(words),
          ),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets("an overdub's punch-out reads Play at the loop start, whatever "
        'the grid', (tester) async {
      seed(
        const LooperState(
          transport: TransportState(quantizeDiv: GridDivision.eighth),
          tracks: [
            Track(
              state: TrackState.overdubbing,
              lengthFrames: 1000,
              pending: true,
              pendingTrigger: ArmTrigger.grid,
            ),
          ],
        ),
      );
      await pump(tester);

      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Loop start'), findsOneWidget);
    });

    const takeEnding = Track(
      state: TrackState.recording,
      lengthFrames: 500,
      pending: true,
      pendingTrigger: ArmTrigger.grid,
    );

    testWidgets('a queued take-end reads Play on the grid', (tester) async {
      seed(
        const LooperState(
          transport: TransportState(quantizeDiv: GridDivision.bar),
          tracks: [takeEnding],
        ),
      );
      await pump(tester);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Next bar'), findsOneWidget);
    });

    testWidgets('a queued take-end reads Overdub under rec/dub', (
      tester,
    ) async {
      seed(
        const LooperState(
          transport: TransportState(
            quantizeDiv: GridDivision.bar,
            recDub: true,
            looperMode: LooperMode.sync,
          ),
          tracks: [takeEnding],
        ),
      );
      await pump(tester);
      expect(find.text('Overdub'), findsOneWidget);
    });

    testWidgets('a queued take-end in Multi reads Play under rec/dub', (
      tester,
    ) async {
      seed(
        const LooperState(
          transport: TransportState(
            quantizeDiv: GridDivision.bar,
            recDub: true,
          ),
          tracks: [takeEnding],
        ),
      );
      await pump(tester);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Overdub'), findsNothing);
    });

    testWidgets('absent on a track with no pending arm', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);

      expect(find.byKey(const Key('tracks_queued_0')), findsNothing);
    });

    testWidgets('the cue is a readout: the tap still reaches the tile', (
      tester,
    ) async {
      seed(
        const LooperState(tracks: [Track(), Track(channel: 1, pending: true)]),
      );
      await pump(tester);

      // The cue ignores the pointer, so the hit lands on the tile.
      await tester.tap(
        find.byKey(const Key('tracks_queued_1')),
        warnIfMissed: false,
      );
      // The tap reaches the tile underneath, which selects; it never records.
      expect(control.state.cursor, 1);
      verifyNever(() => bloc.add(const LooperRecordPressed(1)));
    });
  });

  group('keyboard', () {
    testWidgets('M toggles the tracks mode', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      expect(control.state.mode, InteractionMode.record);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.pump();
      expect(control.state.mode, InteractionMode.mute);
    });

    testWidgets('a number key selects that track', (tester) async {
      seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
      await pump(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
      await tester.pump();
      expect(control.state.cursor, 1);
    });

    testWidgets('record mode: R records the selected track', (tester) async {
      seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
      await pump(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.pump();
      verify(() => bloc.add(const LooperRecordPressed(1))).called(1);
    });

    testWidgets('mute mode: a number key selects and toggles mute', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
      await pump(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM); // -> mute mode
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
      await tester.pump();
      expect(control.state.cursor, 0);
      verify(() => bloc.add(const LooperMuteToggled(0))).called(1);
    });

    testWidgets('Space plays all when nothing is playing', (tester) async {
      seed(
        const LooperState(
          tracks: [Track(state: TrackState.stopped, lengthFrames: 100)],
        ),
      );
      await pump(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      verify(() => bloc.add(const LooperPlayAllPressed())).called(1);
    });

    testWidgets('Space and P stop a track that waits to start (SEG-201)', (
      tester,
    ) async {
      seed(
        const LooperState(
          tracks: [
            Track(
              state: TrackState.stopped,
              wait: TrackWait.start,
              lengthFrames: 100,
            ),
          ],
        ),
      );
      await pump(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
      await tester.pump();
      verify(() => bloc.add(const LooperStopAllPressed())).called(1);
      verify(() => bloc.add(const LooperStopPressed(0))).called(1);
      verifyNever(() => bloc.add(const LooperPlayAllPressed()));
    });

    testWidgets('C clears all', (tester) async {
      seed(
        const LooperState(
          tracks: [Track(state: TrackState.stopped, lengthFrames: 100)],
        ),
      );
      await pump(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.pump();
      // Clear-all is a ControlIntents action: every content track is cleared
      // as one grouped edit and re-armed on the engine directly.
      verify(() => repository.clearAll([0])).called(1);
      verify(() => repository.setMute(muted: false)).called(1);
      await settleToasts(tester); // clearing content raises the undo toast
    });
  });

  testWidgets('renaming a track updates its label', (tester) async {
    seed(const LooperState(tracks: [Track()]));
    await pump(tester);
    expect(find.text('TRACK 1'), findsOneWidget);

    await tester.tap(find.byKey(const Key('tracks_name_0')));
    await tester.pumpAndSettle();

    // The console rename sheet reads KeyEvent.character, so it takes keys
    // directly rather than an enterText into a field; Enter is Save.
    for (var i = 0; i < 'TRACK 1'.length; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    }
    for (final ch in 'GUITAR'.split('')) {
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: ch);
    }
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(find.text('GUITAR'), findsOneWidget);
    expect(find.text('TRACK 1'), findsNothing);
    expect(await settings.loadTrackNames(), {0: 'GUITAR'});
  });

  group('mute-mode visuals', () {
    final looper = AppTheme.neon.extension<LooperTheme>()!;

    Finder peakMeter(int channel) => find.byWidgetPredicate(
      (widget) => widget is TrackPeakMeter && widget.channel == channel,
    );

    // The top and foot colours of the meter's gradient fill in a track tile
    // (SEG-114).
    List<Color> gradientOf(WidgetTester tester, int channel) {
      final fill =
          tester
                  .widget<FractionallySizedBox>(
                    find.descendant(
                      of: peakMeter(channel),
                      matching: find.byType(FractionallySizedBox),
                    ),
                  )
                  .child!
              as Container;
      return ((fill.decoration! as BoxDecoration).gradient! as LinearGradient)
          .colors;
    }

    List<Color> stage(LooperMeterState state) {
      final g = looper.stageMeterGradient(state);
      return [g.top, g.bottom];
    }

    // The meter fill fraction (the _PeakBar's height factor) for a tile.
    double fillOf(WidgetTester tester, int channel) => tester
        .widget<FractionallySizedBox>(
          find.descendant(
            of: peakMeter(channel),
            matching: find.byType(FractionallySizedBox),
          ),
        )
        .heightFactor!;

    testWidgets('a stopped loaded track empties its well (TrackMeter)', (
      tester,
    ) async {
      const playing = LooperState(
        tracks: [Track(state: TrackState.playing, lengthFrames: 1000)],
      );
      setLevels(const MeterLevels(tracks: [TrackLevels(peak: 0.81)]));
      const stopped = LooperState(
        tracks: [Track(state: TrackState.stopped, lengthFrames: 1000)],
      );
      final controller = StreamController<LooperState>();
      addTearDown(controller.close);
      var current = playing;
      when(() => bloc.state).thenAnswer((_) => current);
      whenListen(bloc, controller.stream, initialState: playing);
      await pump(tester);

      final live = fillOf(tester, 0);
      expect(live, greaterThan(0));

      // Stop: the track reports peak 0 and the bar follows it down.
      current = stopped;
      controller.add(stopped);
      setLevels(const MeterLevels(tracks: [TrackLevels.silent]));
      await tester.pump();
      await tester.pump();
      expect(fillOf(tester, 0), 0);
    });

    testWidgets('a rising level moves the bar', (tester) async {
      // The companion to the freeze test above, and the guard #646 needs: that
      // one asserts the fill STAYS PUT, so it passes whether or not updates
      // reach the column. The level now arrives on the repository's meter
      // stream (#1301), so a meter that stopped following it would freeze
      // every meter on the console with the rest of the suite still green.
      const playing = LooperState(
        tracks: [Track(state: TrackState.playing, lengthFrames: 1000)],
      );
      seed(playing);
      setLevels(const MeterLevels(tracks: [TrackLevels(peak: 0.2)]));
      await pump(tester);

      final before = fillOf(tester, 0);
      setLevels(const MeterLevels(tracks: [TrackLevels(peak: 0.9)]));
      await tester.pump();
      await tester.pump();

      expect(
        fillOf(tester, 0),
        greaterThan(before),
        reason:
            'a level change no longer reaches TrackColumn -- the '
            '_TrackSlot selector has stopped yielding new tracks (see #646)',
      );
    });

    testWidgets('a track with nothing recorded has no bar (height 0)', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()])); // empty, no content
      await pump(tester);

      final box = tester.widget<FractionallySizedBox>(
        find.descendant(
          of: peakMeter(0),
          matching: find.byType(FractionallySizedBox),
        ),
      );
      expect(box.heightFactor, 0.0);
    });

    testWidgets('the meter is the track state gradient', (tester) async {
      seed(
        const LooperState(
          tracks: [
            Track(state: TrackState.recording),
            Track(channel: 1, state: TrackState.playing),
          ],
        ),
      );
      await pump(tester);
      expect(gradientOf(tester, 0), stage(LooperMeterState.recording));
      expect(gradientOf(tester, 1), stage(LooperMeterState.playing));
      // The TrackMeter board's greens while playing.
      expect(gradientOf(tester, 1), const [
        Color(0xFF5BE85A),
        Color(0xFF1F7A1E),
      ]);
    });

    testWidgets('a muted track uses the muted gradient', (tester) async {
      seed(
        const LooperState(
          tracks: [Track(state: TrackState.playing, muted: true)],
        ),
      );
      await pump(tester);
      expect(gradientOf(tester, 0), stage(LooperMeterState.muted));
    });

    testWidgets('the selected column wears a 4px white ring inside its '
        'edge (TrackMeter)', (tester) async {
      control.selectTrack(0);
      seed(
        const LooperState(
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 1000), // selected
            Track(channel: 1, state: TrackState.playing, lengthFrames: 1000),
          ],
        ),
      );
      await pump(tester);

      Container frame(int channel) => tester.widget<Container>(
        find
            .descendant(
              of: find.byKey(Key('tracks_column_$channel')),
              matching: find.byType(Container),
            )
            .first,
      );
      Border? ring(int channel) =>
          (frame(channel).foregroundDecoration as BoxDecoration?)?.border
              as Border?;
      Border edge(int channel) =>
          (frame(channel).decoration! as BoxDecoration).border! as Border;

      expect(ring(0)!.top.color, StagePalette.standard.ink);
      expect(ring(0)!.top.width, 4);
      expect(ring(1), isNull);
      expect(edge(1).top.color, StagePalette.standard.columnEdge);
      expect(edge(1).top.width, 2);
    });

    testWidgets('track tiles have no glow shadow', (tester) async {
      seed(
        const LooperState(
          tracks: [
            Track(state: TrackState.recording),
            Track(channel: 1),
          ],
        ),
      );
      await pump(tester);

      final tile = tester.widget<Container>(
        find
            .ancestor(
              of: find.byKey(const Key('tracks_tile_0')),
              matching: find.byType(Container),
            )
            .first,
      );
      final decoration = tile.decoration! as BoxDecoration;
      expect(decoration.boxShadow, anyOf(isNull, isEmpty));
    });
  });

  group('layout', () {
    testWidgets('the band leads the track run', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);

      final stageTop = tester.getTopLeft(find.byType(TracksView)).dy;
      final bar = tester.getRect(find.byKey(const Key('stage_top_bar')));
      final run = tester.getRect(find.byKey(const Key('stage_track_run')));

      expect(bar.top, stageTop);
      expect(bar.height, StageTopBar.height);
      expect(run.top, greaterThan(bar.bottom));
    });

    testWidgets("the band says what another device's clock does, and keeps its "
        'width', (tester) async {
      Finder clock() => find.byKey(const Key('stage_band_clock'));
      var width = 0.0;
      for (final (state, words) in const [
        (ClockState.internal, null),
        (ClockState.waiting, 'Waiting for clock'),
        (ClockState.synced, 'Sets the tempo'),
        (ClockState.lost, 'Clock lost'),
      ]) {
        seed(
          LooperState(
            transport: TransportState(
              tempoBpm: 84,
              clock: ClockStatus(state: state),
            ),
            tracks: const [Track()],
          ),
        );
        await pump(tester);
        await tester.pumpAndSettle();
        if (words == null) {
          expect(clock(), findsNothing);
        } else {
          expect(
            tester
                .widget<AppText>(
                  find.byKey(const Key('stage_band_clock_state')),
                )
                .data,
            words,
          );
          final now = tester.getSize(clock()).width;
          expect(now, width == 0 ? now : width);
          width = now;
        }
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('the band shows no Loop speed at 1x', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      expect(find.byKey(const Key('stage_band_speed')), findsNothing);
    });

    testWidgets('the band shows the Loop speed before the tempo while the '
        'loop plays at another speed', (tester) async {
      seed(const LooperState(tracks: [Track()], speed: SpeedFactor.twice));
      await pump(tester);
      await tester.pumpAndSettle();
      final marker = find.byKey(const Key('stage_band_speed'));
      expect(
        find.descendant(of: marker, matching: find.text('Loop speed')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: marker, matching: find.text('2×')),
        findsOneWidget,
      );
      final mode = tester.getRect(find.byKey(const Key('stage_band_mode')));
      expect(tester.getRect(marker).right, lessThan(mode.left));
      // Both blocks have two lines, on the same two baselines.
      expectLevel(tester, [
        find.descendant(of: marker, matching: find.text('2×')),
        find.byKey(const Key('stage_band_mode_name')),
      ]);
      expectLevel(tester, [
        find.descendant(of: marker, matching: find.text('Loop speed')),
        find.byKey(const Key('stage_band_start_rule')),
      ]);
    });

    testWidgets('the band reads the tempo, the loop mode and its start rule', (
      tester,
    ) async {
      seed(
        const LooperState(
          transport: TransportState(
            tempoBpm: 84,
            tempoSource: TempoSource.manual,
            looperMode: LooperMode.sync,
          ),
          tracks: [Track()],
        ),
      );
      await pump(tester);

      expect(find.text('84'), findsOneWidget);
      expect(find.text('BPM · 4/4'), findsOneWidget);
      expect(find.text('SYNC'), findsOneWidget);
      expect(find.text('Starts on the bar'), findsOneWidget);
    });

    testWidgets("a count-in shows the bar's beats left of the tempo, the "
        'one sounding lit, and the session name stays (SEG-232)', (
      tester,
    ) async {
      seed(
        const LooperState(
          transport: TransportState(
            tempoBpm: 120,
            tempoSource: TempoSource.manual,
            countingIn: true,
            countInBeatsLeft: 3,
          ),
          tracks: [Track()],
        ),
      );
      await pump(tester);

      final beats = find.byKey(const Key('stage_count_in'));
      expect(
        find.descendant(
          of: find.byKey(const Key('stage_top_bar')),
          matching: beats,
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: beats, matching: find.text('COUNT-IN')),
        findsOneWidget,
      );
      expect(
        tester.getRect(beats).right,
        lessThan(
          tester.getRect(find.byKey(const Key('stage_band_tempo'))).left,
        ),
      );
      expect(find.byKey(const Key('stage_session_name')), findsOneWidget);
      expect(find.text('BPM · 4/4'), findsOneWidget);
    });

    test("the lit beat is the one sounding: the count ends on the bar's "
        'last beat', () {
      expect(StageCountInBeats.litBeat(4, 4), 0);
      expect(StageCountInBeats.litBeat(3, 4), 1);
      expect(StageCountInBeats.litBeat(1, 4), 3);
      expect(StageCountInBeats.litBeat(8, 4), 0);
      expect(StageCountInBeats.litBeat(2, 3), 1);
    });

    testWidgets('a count-in keeps counting beside a standing must-act '
        'message (SEG-232)', (tester) async {
      seed(
        const LooperState(
          transport: TransportState(
            tempoBpm: 120,
            tempoSource: TempoSource.manual,
            countingIn: true,
            countInBeatsLeft: 3,
          ),
          tracks: [Track()],
        ),
      );
      await pump(tester);
      notices.raise(
        Notice(
          id: 'lost',
          tone: NoticeTone.critical,
          title: (_) => 'Audio device lost',
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const Key('stage_count_in')), findsOneWidget);
      expect(find.text('Audio device lost'), findsOneWidget);
      notices.clear('lost');
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('one message giving way to another fades out, then the '
        'next fades in, never both at once (SEG-230)', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      double opacityOf(String text) => tester
          .widget<FadeTransition>(
            find
                .ancestor(
                  of: find.text(text),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;
      Notice said(String id, String label) => Notice(
        id: id,
        title: (_) => id,
        action: NoticeAction(label: (_) => label, onPressed: () {}),
      );

      notices.show(said('Cleared', 'Undo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(opacityOf('Undo'), 1);

      notices.show(said('Restored', 'Redo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(opacityOf('Undo'), inExclusiveRange(0, 1));
      expect(find.text('Redo'), findsNothing);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Undo'), findsNothing);
      expect(opacityOf('Redo'), lessThan(1));
      await tester.pump(const Duration(milliseconds: 80));
      expect(opacityOf('Redo'), 1);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('a message said again while it fades out fades back in '
        '(SEG-230)', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      Notice saved() => Notice(id: 'saved', title: (_) => 'Saved');
      double opacity() => tester
          .widget<FadeTransition>(
            find
                .ancestor(
                  of: find.text('Saved'),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;

      notices.show(saved());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      notices.clear('saved');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(opacity(), lessThan(1));
      notices.show(saved());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(opacity(), 1);
      await tester.pump(const Duration(seconds: 10));
    });

    for (final (name, locale, action) in const [
      ('with an action', Locale('en'), true),
      ('without one', Locale('en'), false),
      ('in Spanish', Locale('es'), true),
    ]) {
      testWidgets('a band message and its line centre on the band, x = 960, '
          '$name (SEG-230)', (tester) async {
        seed(const LooperState(tracks: [Track()]));
        await pump(tester, locale: locale);
        notices.show(
          Notice(
            id: 'plugged',
            icon: NoticeIcon.plugZap,
            title: (l10n) => l10n.audioPluggedTitle('X'),
            action: action
                ? NoticeAction(
                    id: 'plugged_use',
                    // Short: the test font draws every letter a full em, so
                    // a real label leaves the words no room in this band.
                    label: (_) => 'Go',
                    onPressed: () {},
                  )
                : null,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        final parts = [
          find.byKey(const Key('notice_glyph')),
          find.descendant(
            of: find.byKey(const Key('notice_bar_text')),
            matching: find.byType(RichText),
          ),
        ];
        // The Spanish readouts leave the test font too little room for the
        // button; the message stays centred without it.
        final button = find.byKey(const Key('plugged_use'));
        if (action && locale.languageCode == 'en') {
          expect(button, findsOneWidget);
        }
        if (button.evaluate().isNotEmpty) parts.add(button);
        final group = parts
            .map((part) => tester.getRect(part.first))
            .reduce((a, b) => a.expandToInclude(b));
        expect(group.center.dx, moreOrLessEquals(960, epsilon: 0.5));
        final line = tester.getRect(
          find.byKey(const Key('notice_bar_time_left')),
        );
        expect(line.center.dx, moreOrLessEquals(960, epsilon: 0.5));
        await tester.pump(const Duration(seconds: 10));
      });
    }

    testWidgets("a scaled band keeps a message's line on its edge (SEG-274)", (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester, size: const Size(1024, 600));
      notices.show(Notice(id: 'saved', title: (_) => 'Saved'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final band = tester.getRect(find.byKey(const Key('stage_top_bar')));
      final line = tester.getRect(
        find.byKey(const Key('notice_bar_time_left')),
      );
      expect(line.bottom, moreOrLessEquals(band.bottom, epsilon: 0.5));
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('with no count-in a standing must-act message keeps the '
        'line', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      notices.raise(
        Notice(
          id: 'lost',
          tone: NoticeTone.critical,
          title: (_) => 'Audio device lost',
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Audio device lost'), findsOneWidget);
      expect(find.byKey(const Key('stage_count_in')), findsNothing);
      notices.clear('lost');
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('fixed slot geometry (#1308)', () {
    const sizes = [Size(1024, 600), Size(1920, 1080)];

    /// Mounts the stage afresh, so every const readout re-reads its mocked
    /// state.
    Future<void> remount(WidgetTester tester, Size size) async {
      await tester.pumpWidget(const SizedBox());
      await pump(tester, size: size);
    }

    Rect rectOf(WidgetTester tester, String key) =>
        tester.getRect(find.byKey(Key(key)));

    void name(String? value) =>
        when(() => session.state)
            .thenReturn(SessionState(currentSessionName: value));

    for (final size in sizes) {
      final at = '${size.width.toInt()}x${size.height.toInt()}';

      testWidgets('the title leads the band, level with it ($at)', (
        tester,
      ) async {
        seed(const LooperState(tracks: [Track()]));
        name('Set');
        await pump(tester, size: size);
        final bar = rectOf(tester, 'stage_top_bar');
        final title = rectOf(tester, 'stage_session_name');
        expect(title.left, lessThan(bar.center.dx));
        expect(title.left, greaterThan(bar.left));
        // The foot mode chip sits under it, so the pair is centred.
        expect(title.top, greaterThan(bar.top));
        expect(title.bottom, lessThanOrEqualTo(bar.center.dy + 16));
      });

      testWidgets('the title and the foot mode chip 6 under it are centred as '
          'a pair, and without the chip the title keeps the 6 ($at)', (
        tester,
      ) async {
        seed(const LooperState(tracks: [Track()]));
        name('Set');
        // The band's row is scaled down in a window narrower than it.
        final scale = StageTopBar.rowScale(size.width);
        await pump(tester, size: size);
        final bar = rectOf(tester, 'stage_top_bar');
        final middle = bar.top + (bar.height - StageTopBar.rule) / 2;
        var title = rectOf(tester, 'stage_session_name');
        expect(title.center.dy, moreOrLessEquals(middle - 3 * scale));

        control.setMode(InteractionMode.mute);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        title = rectOf(tester, 'stage_session_name');
        final chip = rectOf(tester, 'stage_foot_mode');
        expect(chip.top, moreOrLessEquals(title.bottom + 6 * scale));
        expect((title.top + chip.bottom) / 2, moreOrLessEquals(middle));
        // The chip takes its own touches, over the foot of the name's button.
        await tester.tapAt(chip.topCenter + const Offset(0, 1));
        await tester.pump();
        expect(control.state.mode, InteractionMode.record);
        expect(find.byKey(const Key('stage_session_menu')), findsNothing);
      });

      testWidgets('a long title is ellipsized, clear of the trailing groups '
          '($at)', (tester) async {
        seed(const LooperState(tracks: [Track()]));
        name('An extremely long session name that cannot fit ' * 4);
        await pump(tester, size: size);
        expect(tester.takeException(), isNull);
        final title = rectOf(tester, 'stage_session_name');
        expect(
          title.right,
          lessThanOrEqualTo(rectOf(tester, 'stage_band_tempo').left),
        );
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.byKey(const Key('stage_session_name')),
            matching: find.byType(RichText),
          ),
        );
        expect(paragraph.didExceedMaxLines, isTrue);
      });

      testWidgets('band readouts changing never move the buttons, and the '
          'loop mode keeps its right edge ($at)', (tester) async {
        const keys = ['stage_menu_button', 'stage_lock'];
        final variants = <(LooperState, RecordTiming)>[
          (const LooperState(tracks: [Track()]), RecordTiming.bar),
          (
            const LooperState(
              transport: TransportState(
                tempoBpm: 120,
                tempoSource: TempoSource.manual,
                countingIn: true,
                countInBeatsLeft: 3,
                looperMode: LooperMode.band,
              ),
              tracks: [Track()],
            ),
            RecordTiming.loopStart,
          ),
          (
            const LooperState(
              transport: TransportState(
                tempoBpm: 84.5,
                tempoSource: TempoSource.manual,
                looperMode: LooperMode.sync,
              ),
              tracks: [Track()],
            ),
            RecordTiming.sixteenth,
          ),
        ];
        List<Rect>? first;
        double? modeRight;
        for (final (looper, timing) in variants) {
          seed(looper);
          recordTiming = _recordTiming(timing);
          await remount(tester, size);
          expect(tester.takeException(), isNull);
          final rects = [for (final key in keys) rectOf(tester, key)];
          first ??= rects;
          expect(rects, first);
          // The mode is as wide as its words; its right edge stays.
          final right = rectOf(tester, 'stage_band_mode').right;
          modeRight ??= right;
          expect(right, closeTo(modeRight, 0.01));
          // The tempo sits the board's 20 from the mode's words, past each
          // readout's 6 of press padding, in the row's scale.
          expect(
            rectOf(tester, 'stage_band_mode').left -
                rectOf(tester, 'stage_band_tempo').right,
            closeTo((20 + 2 * 6) * StageTopBar.rowScale(size.width), 0.01),
          );
        }
      });
    }
  });

  group('accessibility', () {
    testWidgets('track tile is a labelled button naming its state', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);

      final node = tester.getSemantics(find.byKey(const Key('tracks_tile_0')));
      // Colour-only meter state (1.4.1) is named in the accessible label, and
      // the tile carries a button role (4.1.2).
      expect(node.label, contains('empty'));
      expect(node, isSemantics(isButton: true));
      handle.dispose();
    });

    testWidgets('a tile exposes a tap action for screen readers (4.1.2)', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);

      // The labelled tile must keep a tap semantics action so VoiceOver/
      // TalkBack can activate it (the actual record path is covered by the
      // pointer-tap test above).
      expect(
        tester.getSemantics(find.byKey(const Key('tracks_tile_0'))),
        isSemantics(isButton: true, hasTapAction: true),
      );
      handle.dispose();
    });

    testWidgets('Tab is not swallowed by the tracks key handler', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);

      // The root Focus consumes plain keys (so macOS does not beep) but must
      // let Tab through, or keyboard focus can never reach the tiles (2.1.2).
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, isNotNull);
      // No exception; the tile targets are focusable.
      expect(find.byType(FocusableTapTarget), findsWidgets);
    });
  });

  group('performance recorder', () {
    testWidgets('a take the salvage could not recover is announced (#1198)', (
      tester,
    ) async {
      whenListen(
        performanceRecorder,
        Stream.fromIterable(const [
          PerformanceRecorderIdle(recovering: true),
          PerformanceRecorderIdle(notRecovered: 1),
        ]),
        initialState: const PerformanceRecorderIdle(),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.pump();

      expect(said.titles, ['This take could not be recovered.']);
      final en = lookupAppLocalizations(const Locale('en'));
      expect(said.shown.single.body!(en), 'Its files are kept.');
      // Try again salvages it again: a salvage the app did not survive is
      // not started again on its own (#1747).
      final action = said.shown.single.action!;
      expect(action.label(en), 'Try again');
      when(performanceRecorder.retryRecovery).thenAnswer((_) async {});
      action.onPressed();
      await tester.pump();
      verify(performanceRecorder.retryRecovery).called(1);
      // Said in the failure's place; the take still not recovered (the
      // recorder's state) says nothing more.
      expect(said.titles, [
        'This take could not be recovered.',
        'Recovering the take.',
      ]);
      await tester.pump(const Duration(seconds: 8));
    });

    testWidgets('Try again that recovers every take says so (#1747)', (
      tester,
    ) async {
      whenListen(
        performanceRecorder,
        Stream.fromIterable(const [
          PerformanceRecorderIdle(recovering: true),
          PerformanceRecorderIdle(notRecovered: 1),
        ]),
        initialState: const PerformanceRecorderIdle(),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.pump();
      final action = said.shown.single.action!;
      when(performanceRecorder.retryRecovery).thenAnswer((_) async {
        when(() => performanceRecorder.state)
            .thenReturn(const PerformanceRecorderIdle());
      });

      action.onPressed();
      await tester.pump();

      expect(said.titles.last, 'The take was recovered.');
      expect(said.shown.last.tone, NoticeTone.success);
      await tester.pump(const Duration(seconds: 8));
    });

    testWidgets('A toggles arm', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.pump();
      verify(performanceRecorder.toggleArm).called(1);
    });

    testWidgets('a key an instrument plays is not a shortcut, and says so '
        'once per instrument (#1197 D9)', (tester) async {
      final keys = _MockComputerKeys();
      var state = const ComputerKeysState(
        claims: {'A': (id: 'k1', name: 'Electric keys')},
      );
      when(() => keys.state).thenAnswer((_) => state);
      when(() => keys.markTold(any())).thenAnswer((call) {
        final label = call.positionalArguments.single as String;
        state = state.copyWith(
          told: {...state.told, label: state.claims[label]!.id},
        );
      });
      final passed = <LogicalKeyboardKey>[];
      seed(const LooperState(tracks: [Track()]));
      await pump(
        tester,
        computerKeys: keys,
        onAncestorKey: (_, event) {
          if (event is KeyDownEvent) passed.add(event.logicalKey);
          return KeyEventResult.ignored;
        },
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.pump();
      verifyNever(performanceRecorder.toggleArm);
      expect(passed, [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyA]);
      verify(() => keys.markTold('A')).called(1);
      const told =
          'The A key plays Electric keys, so it is not a Tracks shortcut '
          'while its computer keys are on.';
      expect(said.titles.where((t) => t == told), hasLength(1));
      // The key comes to play another instrument of the same name: that is
      // said once too.
      state = state.copyWith(claims: {'A': (id: 'k2', name: 'Electric keys')});
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.pump();
      verify(() => keys.markTold('A')).called(1);
      expect(said.titles.where((t) => t == told), hasLength(2));
      // With Cmd held, the key is the shortcut's again.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      // Unclaimed keys stay shortcuts.
      state = const ComputerKeysState();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.pump();
      verify(performanceRecorder.toggleArm).called(1);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets(
      'a boot-time salvage emission opens no dialog — crash recovery runs '
      'silently in the repository, and even its busy flag is not a prompt '
      '(#679)',
      (tester) async {
        whenListen(
          performanceRecorder,
          Stream.fromIterable(const [
            PerformanceRecorderIdle(recovering: true),
            PerformanceRecorderIdle(),
          ]),
          initialState: const PerformanceRecorderIdle(),
        );
        seed(const LooperState(tracks: [Track()]));
        await pump(tester);
        await tester.pump();

        expect(find.byType(SystemSheet), findsNothing);
      },
    );

    /// The saved notice waits until the SAVING pill has gone (SEG-242).
    Future<void> fillPill(WidgetTester tester) async {
      for (var frame = 0; frame < 60; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    testWidgets('a take saved by a second try during a shutdown is not said '
        'to be unsaved once Segno stays on (SEG-275)', (tester) async {
      final states = StreamController<PerformanceRecorderState>();
      addTearDown(states.close);
      whenListen(
        performanceRecorder,
        states.stream,
        initialState: const PerformanceRecorderFinalizing(),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      Future<void> become(PerformanceRecorderState state) async {
        states.add(state);
        await tester.pump();
        await tester.pump();
      }

      const notSaved = PerformanceRecorderIdle(
        takeFailed: PerformanceTakeFailure.notSaved,
      );
      notices.setHeld(held: true);
      await become(notSaved);
      await become(const PerformanceRecorderFinalizing());
      await become(const PerformanceRecorderRendering(percent: 10));
      notices.setHeld(held: false);
      await tester.pump();
      expect(notices.state.message, isNull);

      // A second try that fails too says so.
      await become(notSaved);
      expect(notices.state.message, isNotNull);
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets('a saved take says so in the band, with its length, its '
        'tracks and the way to the Library; nothing opens (SEG-232)', (
      tester,
    ) async {
      whenListen(
        performanceRecorder,
        Stream.fromIterable(const [
          PerformanceRecorderCompleted(
            PerformanceRecordDone('/tmp/perf-1'),
            duration: Duration(minutes: 6, seconds: 12),
            tracks: [
              DawTrack(
                name: 'T1',
                group: DawGroup(name: 'Track 1'),
              ),
              DawTrack(
                name: 'T1 B',
                group: DawGroup(name: 'Track 1'),
              ),
              DawTrack(
                name: 'T2',
                group: DawGroup(name: 'Track 2'),
              ),
            ],
          ),
        ]),
        initialState: const PerformanceRecorderRendering(percent: 100),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.pump();
      expect(said.titles, isEmpty);
      await fillPill(tester);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.byType(SystemSheet), findsNothing);
      expect(said.titles, ['Recording saved']);
      final saved = said.shown.single;
      expect(saved.tone, NoticeTone.success);
      expect(saved.body!(l10n), '6:12 · 2 tracks');
      expect(saved.action!.label(l10n), 'Library');
      await tester.pump(const Duration(seconds: 10));
    });

    Finder messageGroup() => find.byWidgetPredicate((widget) {
      final key = widget.key;
      return widget is Row &&
          key is ValueKey<String> &&
          key.value.startsWith('notice_bar_');
    });

    const savedTake = PerformanceRecorderCompleted(
      PerformanceRecordDone('/tmp/perf-1'),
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
      ],
    );

    for (final locale in const [Locale('en'), Locale('es')]) {
      for (final scene in const ['saved', 'auto_stop']) {
        testWidgets('the $scene message is centred on the band, 960, '
            '(${locale.languageCode}) and never slides in (SEG-232)', (
          tester,
        ) async {
          final states = StreamController<PerformanceRecorderState>();
          addTearDown(states.close);
          whenListen(
            performanceRecorder,
            states.stream,
            initialState: const PerformanceRecorderRendering(percent: 100),
          );
          seed(const LooperState(tracks: [Track()]));
          await pump(tester, locale: locale);
          if (scene == 'saved') {
            states.add(savedTake);
          } else {
            notices.show(
              Notice(
                id: AppNoticeId.performance,
                tone: NoticeTone.warning,
                title: (l10n) =>
                    perfStoppedTitle(l10n, PerformanceStopReason.idle),
                body: (l10n) => l10n.perfStoppedKept,
                explains: true,
              ),
            );
          }
          await tester.pump();
          // Every frame of its entrance, and after: on the centre.
          for (var frame = 0; frame < 60; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            if (messageGroup().evaluate().isEmpty) continue;
            expect(tester.getRect(messageGroup()).center.dx, closeTo(960, 0.5));
          }
          final group = tester.getRect(messageGroup());
          final name = tester.getRect(
            find.byKey(const Key('stage_session_name')),
          );
          expect(name.left, StageTopBar.bandInset);
          expect(group.left, greaterThanOrEqualTo(name.right + 24));
          expect(
            group.right,
            lessThanOrEqualTo(
              tester.getRect(find.byKey(const Key('stage_band_tempo'))).left,
            ),
          );
          await tester.pump(const Duration(seconds: 10));
        });
      }
    }

    testWidgets('with every readout on the right up, a must-act message '
        'still shows on the centre, over them, and the backing pill gives '
        'way first (SEG-232)', (tester) async {
      backing = stageBacking(
        const BackingCubitState(
          backing: BackingState(
            loaded: BackingItem(
              digest: 'a',
              name: 'A very long backing track name for the whole set',
            ),
            player: BackingPlayerState(
              transport: BackingTransport.playing,
              position: 42 * 48000,
              frames: 190 * 48000,
              sampleRate: 48000,
            ),
          ),
        ),
      );
      whenListen(
        performanceRecorder,
        const Stream<PerformanceRecorderState>.empty(),
        initialState: const PerformanceRecorderArmed(
          elapsed: Duration(minutes: 3, seconds: 42),
          overrun: false,
        ),
      );
      seed(
        const LooperState(
          transport: TransportState(
            tempoBpm: 120,
            tempoSource: TempoSource.manual,
            countingIn: true,
            countInBeatsLeft: 3,
          ),
          tracks: [Track()],
        ),
      );
      await pump(tester);
      notices.raise(
        Notice(
          id: 'lost',
          tone: NoticeTone.critical,
          title: (_) => 'Audio device lost',
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.takeException(), isNull);

      for (final readout in const [
        'stage_count_in',
        'stage_rec_timer',
        'stage_backing_pill',
        'stage_band_tempo',
        'stage_menu_button',
      ]) {
        expect(find.byKey(Key(readout)), findsOneWidget, reason: readout);
      }
      final group = tester.getRect(messageGroup());
      expect(group.center.dx, closeTo(960, 0.5));
      expect(group.width, greaterThan(60));
      expect(find.text('Audio device lost'), findsOneWidget);
      // The message is drawn over the readouts that reach past the centre.
      final message = find.text('Audio device lost');
      expect(
        tester
            .hitTestOnBinding(tester.getCenter(message))
            .path
            .any(
              (entry) =>
                  entry.target is RenderParagraph &&
                  (entry.target as RenderParagraph).text.toPlainText() ==
                      'Audio device lost',
            ),
        isTrue,
      );
      // The backing pill gave way first: its play mark alone.
      expect(
        tester.getSize(find.byKey(const Key('stage_backing_pill'))).width,
        64,
      );
      // The tempo, the mode and the buttons keep their places at the end,
      // the backing pill before them, nothing over them.
      expect(
        tester.getRect(find.byKey(const Key('stage_menu_button'))).right,
        lessThanOrEqualTo(1920 - StageTopBar.bandInset),
      );
      expect(
        tester.getRect(find.byKey(const Key('stage_band_tempo'))).left,
        greaterThanOrEqualTo(
          tester.getRect(find.byKey(const Key('stage_backing_pill'))).right,
        ),
      );
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('the band’s name, tempo and buttons stay put from REC '
        'through SAVING to the saved message (SEG-232)', (tester) async {
      final states = StreamController<PerformanceRecorderState>();
      addTearDown(states.close);
      whenListen(
        performanceRecorder,
        states.stream,
        initialState: const PerformanceRecorderIdle(),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      List<Rect> fixed() => [
        for (final key in const [
          'stage_session_name',
          'stage_band_tempo',
          'stage_band_mode',
          'stage_menu_button',
          'stage_lock',
        ])
          tester.getRect(find.byKey(Key(key))),
      ];
      final before = fixed();
      for (final state in const <PerformanceRecorderState>[
        PerformanceRecorderArmed(
          elapsed: Duration(minutes: 3, seconds: 42),
          overrun: false,
        ),
        PerformanceRecorderFinalizing(),
        PerformanceRecorderRendering(percent: 64),
        savedTake,
      ]) {
        states.add(state);
        await tester.pump();
        // Long enough for the pill to fill and the saved message to show.
        for (var frame = 0; frame < 100; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(fixed(), before);
        }
      }
      expect(messageGroup(), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('a take that stopped on its own opens no dialog while it '
        'renders or once it is done: nobody is there (#1767)', (tester) async {
      whenListen(
        performanceRecorder,
        Stream.fromIterable(const [
          PerformanceRecorderRendering(percent: 10, stoppedOnItsOwn: true),
          PerformanceRecorderCompleted(
            PerformanceRecordStoppedEarly(
              '/tmp/perf-1',
              PerformanceStopReason.idle,
            ),
          ),
        ]),
        initialState: const PerformanceRecorderIdle(),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.pump();
      await tester.pump();

      expect(find.byType(SystemSheet), findsNothing);
      // PerformanceAutoStopNotice says why when the player is back.
      expect(said.titles, isEmpty);
    });

    testWidgets('a take a session change ended opens no dialog over the new '
        'session: the stage says it was saved (#1229, #1910)', (tester) async {
      whenListen(
        performanceRecorder,
        Stream.fromIterable(const [
          PerformanceRecorderRendering(percent: 10, endedBySessionChange: true),
          PerformanceRecorderCompleted(
            PerformanceRecordDone('/tmp/perf-1'),
            endedBySessionChange: true,
          ),
        ]),
        initialState: const PerformanceRecorderIdle(),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.pump();
      await tester.pump();

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.byType(SystemSheet), findsNothing);
      expect(said.titles, [l10n.perfSaved]);
      expect(said.shown.single.tone, NoticeTone.success);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('a take that dropped frames says so in the band in place of '
        'saved (SEG-232)', (tester) async {
      whenListen(
        performanceRecorder,
        Stream.fromIterable(const [
          PerformanceRecorderRendering(percent: 10, endedBySessionChange: true),
          PerformanceRecorderCompleted(
            PerformanceRecordDone('/tmp/perf-1'),
            hadGlitch: true,
            endedBySessionChange: true,
          ),
        ]),
        initialState: const PerformanceRecorderIdle(),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.pump();
      await tester.pump();

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(said.titles, [l10n.perfCaptureGlitch]);
      expect(said.shown.single.tone, NoticeTone.warning);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('a take that did not come out whole says so in the band '
        '(SEG-232)', (tester) async {
      whenListen(
        performanceRecorder,
        Stream.fromIterable(const [
          PerformanceRecorderRendering(percent: 10, endedBySessionChange: true),
          PerformanceRecorderCompleted(
            PerformanceRecordPartial('/tmp/perf-1'),
            endedBySessionChange: true,
          ),
        ]),
        initialState: const PerformanceRecorderIdle(),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.pump();
      await tester.pump();

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(said.titles, [l10n.perfPartial]);
      expect(said.shown.single.tone, NoticeTone.warning);
      await tester.pump(const Duration(seconds: 10));
    });

    for (final (name, result, glitch) in const [
      ('saved', PerformanceRecordDone('/tmp/perf-1'), false),
      ('dropped frames', PerformanceRecordDone('/tmp/perf-1'), true),
      ('partial', PerformanceRecordPartial('/tmp/perf-1'), false),
    ]) {
      testWidgets('the $name notice opens the Library on the take (SEG-142)', (
        tester,
      ) async {
        whenListen(
          performanceRecorder,
          Stream.value(PerformanceRecorderCompleted(result, hadGlitch: glitch)),
          initialState: const PerformanceRecorderIdle(),
        );
        seed(const LooperState(tracks: [Track()]));
        final pushed = <Route<dynamic>>[];
        await pump(tester, navigatorObservers: [_PushObserver(pushed.add)]);
        await tester.pump();
        pushed.clear();

        said.shown.single.action!.onPressed();
        await tester.idle();
        final route = pushed.single as PageRouteBuilder<dynamic>;
        expect(route.settings.name, segnoLibraryRouteName);
        // Taken down before it builds against this test's providers.
        final page = route.pageBuilder(
          tester.element(find.byType(Navigator).first),
          kAlwaysCompleteAnimation,
          kAlwaysDismissedAnimation,
        );
        expect((page as LibraryPage).recording!.value, '/tmp/perf-1');
        segnoNavigatorKey.currentState!.removeRoute(route);
        await tester.pump(const Duration(seconds: 10));
      });
    }

    testWidgets('a short-capture auto-discard is said in the band', (
      tester,
    ) async {
      whenListen(
        performanceRecorder,
        Stream.fromIterable(const [
          PerformanceRecorderCompleted.discardedShort(),
        ]),
        initialState: const PerformanceRecorderRendering(percent: 100),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.pump();

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(said.titles, [l10n.perfDiscarded]);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('every refused arm says so in its own message (#1198, '
        '#640)', (tester) async {
      final controller = StreamController<PerformanceRecorderState>();
      addTearDown(controller.close);
      whenListen(
        performanceRecorder,
        controller.stream,
        initialState: const PerformanceRecorderIdle(),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      final busy = l10n.perfArmRefused;

      for (final (refusal, title) in [
        (
          const PerformanceRecorderIdle(
            refusedBy: GuardKind.sessionApply,
            refusal: 1,
          ),
          busy,
        ),
        // Another refusal for the same cause is a new message.
        (
          const PerformanceRecorderIdle(
            refusedBy: GuardKind.sessionApply,
            refusal: 2,
          ),
          busy,
        ),
        (
          const PerformanceRecorderIdle(lowDiskBlocked: true, refusal: 3),
          l10n.perfLowDiskBlocked,
        ),
        // The USB drive in Save to went between the choice and the press.
        (
          const PerformanceRecorderIdle(driveUnavailable: true, refusal: 4),
          l10n.perfArmDriveUnavailable,
        ),
      ]) {
        controller.add(refusal);
        await tester.pump();
        await tester.pump();
        expect(said.titles.last, title);
        expect(notices.state.message?.notice.tone, NoticeTone.warning);
      }
      expect(said.shown, hasLength(4));
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a Capture press while a take is still saved, recovered or '
        'rendered says which, and when Capture is back (#1633)', (
      tester,
    ) async {
      final controller = StreamController<PerformanceRecorderState>();
      addTearDown(controller.close);
      whenListen(
        performanceRecorder,
        controller.stream,
        initialState: const PerformanceRecorderIdle(),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      for (final state in const [
        // The boot salvage converting a raw take: the recovering idle.
        PerformanceRecorderIdle(
          recovering: true,
          busyWith: PerformanceArmBusy.finalizing,
          refusal: 1,
        ),
        PerformanceRecorderIdle(
          busyWith: PerformanceArmBusy.rendering,
          refusal: 2,
        ),
        // Entering a finishing state says nothing; a press in it does.
        PerformanceRecorderFinalizing(refusal: 2),
        PerformanceRecorderFinalizing(
          refusal: 3,
          refusedWith: PerformanceArmBusyRefusal(PerformanceArmBusy.finalizing),
        ),
        PerformanceRecorderRendering(percent: 0, refusal: 3),
        PerformanceRecorderRendering(percent: 50, refusal: 3),
        PerformanceRecorderRendering(
          percent: 50,
          refusal: 4,
          refusedWith: PerformanceArmBusyRefusal(PerformanceArmBusy.rendering),
        ),
        // Still Rendering while the DAW project is written, the engine's
        // render done: the guard table's reason, not the render's.
        PerformanceRecorderRendering(
          percent: 100,
          refusal: 5,
          refusedWith: PerformanceArmGuardRefusal(
            GuardRefused(
              wants: GuardKind.capture,
              blockers: [
                ActiveOperation(
                  kind: GuardKind.sessionApply,
                  scope: GuardScope.internal(),
                  purpose: 'open session',
                ),
              ],
            ),
          ),
        ),
      ]) {
        controller.add(state);
        await tester.pump();
        await tester.pump();
      }

      expect(said.titles, List.filled(5, l10n.perfArmRefused));
      expect(
        [for (final notice in said.shown) notice.body!(l10n)],
        [
          l10n.perfArmBusySaving,
          l10n.perfArmBusyRendering,
          l10n.perfArmBusySaving,
          l10n.perfArmBusyRendering,
          l10n.operationBusy(GuardKind.sessionApply.name),
        ],
      );
      expect(said.shown.every((n) => n.tone == NoticeTone.warning), isTrue);
      await tester.pump(const Duration(seconds: 6));
    });

    for (final (name, size, message) in const [
      ('a message', Size(1920, 1080), true),
      ('a narrow window', Size(1280, 800), false),
    ]) {
      testWidgets('beside $name the recording warnings are one mark, clear '
          'of the timer (SEG-145)', (tester) async {
        final states = StreamController<PerformanceRecorderState>();
        addTearDown(states.close);
        const take = PerformanceRecorderArmed(
          elapsed: Duration(seconds: 4),
          overrun: false,
        );
        whenListen(performanceRecorder, states.stream, initialState: take);
        seed(const LooperState(tracks: [Track()]));
        if (!message) {
          backing = stageBacking(
            const BackingCubitState(
              backing: BackingState(
                loaded: BackingItem(digest: 'a', name: 'Groove in A'),
              ),
            ),
          );
        }
        Future<void> settle() async {
          for (var frame = 0; frame < 60; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
        }

        await pump(tester, size: size);
        if (message) {
          notices.raise(
            Notice(
              id: 'lost',
              tone: NoticeTone.critical,
              title: (_) => 'Audio device lost, and a long explanation of it',
            ),
          );
        }
        await settle();
        final timer = find.byKey(const Key('stage_rec_timer'));
        final words = find.byType(StageNoticeMessage);
        states.add(
          const PerformanceRecorderArmed(
            elapsed: Duration(seconds: 4),
            overrun: true,
            lowDiskWarning: true,
          ),
        );
        await settle();
        expect(find.semantics.byLabel('Low space, Dropouts'), findsOne);
        expect(find.byKey(const Key('stage_rec_low_space')), findsNothing);
        // No smaller than a message's own mark, with the band's gap between
        // it and the timer.
        final mark = tester.getRect(
          find.descendant(
            of: find.byType(StageRecWarnings),
            matching: find.byType(StageGlyphView),
          ),
        );
        final scale = StageTopBar.rowScale(size.width);
        expect(mark.width, greaterThanOrEqualTo(30 * scale));
        expect(
          mark.left - tester.getRect(timer).right,
          greaterThanOrEqualTo(StageBandStatus.gap * scale - 0.01),
        );
        if (message) {
          // The timer gives up its word, so the message keeps its room.
          expect(find.text('REC'), findsNothing);
          expect(find.text('00:04'), findsOneWidget);
        }
        final messageBefore = tester.getRect(words);

        if (message) {
          notices.clear('lost');
          // The message keeps its room while it fades.
          for (var frame = 0; frame < 6; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            expect(tester.getRect(words), messageBefore);
          }
          await settle();
          expect(find.byKey(const Key('stage_rec_low_space')), findsOneWidget);
          expect(find.byKey(const Key('stage_rec_dropouts')), findsOneWidget);
        }
      });
    }

    testWidgets('a stop that fails and leaves the take recording says so '
        '(#1639)', (tester) async {
      whenListen(
        performanceRecorder,
        Stream.fromIterable(const [
          PerformanceRecorderFinalizing(),
          PerformanceRecorderArmed(
            elapsed: Duration(seconds: 5),
            overrun: false,
          ),
        ]),
        initialState: const PerformanceRecorderArmed(
          elapsed: Duration(seconds: 4),
          overrun: false,
        ),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await tester.pump();
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(said.titles, [l10n.perfStopFailed]);
      await tester.pump(const Duration(seconds: 6));
    });

    for (final (name, completed) in const [
      (
        'that did not come out whole',
        PerformanceRecorderCompleted(PerformanceRecordPartial('/tmp/perf-1')),
      ),
      (
        'that dropped frames',
        PerformanceRecorderCompleted(
          PerformanceRecordDone('/tmp/perf-1'),
          hadGlitch: true,
        ),
      ),
    ]) {
      testWidgets('what is said about a take $name waits until the pill has '
          'gone (SEG-242)', (tester) async {
        final controller = StreamController<PerformanceRecorderState>();
        addTearDown(controller.close);
        whenListen(
          performanceRecorder,
          controller.stream,
          initialState: const PerformanceRecorderRendering(percent: 100),
        );
        seed(const LooperState(tracks: [Track()]));
        await pump(tester);
        controller.add(completed);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expect(said.titles, isEmpty);
        expect(find.byKey(const Key('stage_rec_timer')), findsOneWidget);
        await fillPill(tester);
        expect(find.byKey(const Key('stage_rec_timer')), findsNothing);
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        expect(said.titles, [
          if (completed.hadGlitch) l10n.perfCaptureGlitch else l10n.perfPartial,
        ]);
        expect(said.shown.single.tone, NoticeTone.warning);
        await tester.pump(const Duration(seconds: 20));
      });
    }

    testWidgets('a refused arm while the pill still fills says the take was '
        'saved, then why (SEG-242)', (tester) async {
      final controller = StreamController<PerformanceRecorderState>();
      addTearDown(controller.close);
      whenListen(
        performanceRecorder,
        controller.stream,
        initialState: const PerformanceRecorderRendering(percent: 10),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      controller
        ..add(
          const PerformanceRecorderCompleted(
            PerformanceRecordDone('/tmp/perf-1'),
          ),
        )
        ..add(const PerformanceRecorderIdle(lowDiskBlocked: true, refusal: 1));
      await tester.pump();
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(said.titles, [l10n.perfSaved, l10n.perfLowDiskBlocked]);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('renaming (re-emitting Completed with a different path) '
        'says nothing new', (tester) async {
      final controller = StreamController<PerformanceRecorderState>();
      addTearDown(controller.close);
      whenListen(
        performanceRecorder,
        controller.stream,
        initialState: const PerformanceRecorderRendering(percent: 100),
      );
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);

      controller.add(
        const PerformanceRecorderCompleted(
          PerformanceRecordDone('/tmp/perf-1'),
        ),
      );
      await tester.pump();
      controller.add(
        const PerformanceRecorderCompleted(
          PerformanceRecordDone('/tmp/renamed'),
        ),
      );
      await tester.pump();
      await fillPill(tester);
      expect(said.titles, ['Recording saved']);
      await tester.pump(const Duration(seconds: 10));
    });
  });

  group('keyboard refactor parity', () {
    testWidgets('U undoes the selected track', (tester) async {
      seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
      await pump(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyU);
      await tester.pump();
      verify(() => bloc.add(const LooperUndoPressed(1))).called(1);
    });

    testWidgets('Ctrl+Y redoes the selected track', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      verify(() => bloc.add(const LooperRedoPressed(0))).called(1);
    });

    testWidgets('Cmd/Ctrl+Z undoes and Cmd/Ctrl+Shift+Z redoes', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      verify(() => bloc.add(const LooperUndoPressed(0))).called(1);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      verify(() => bloc.add(const LooperRedoPressed(0))).called(1);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    });

    testWidgets(
      'Cmd/Ctrl+Shift+C restores every track holding a clear restore point',
      (tester) async {
        seed(
          const LooperState(
            tracks: [
              Track(clearRestore: true),
              Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
              Track(channel: 2, clearRestore: true),
            ],
          ),
        );
        when(() => repository.undo(channel: any(named: 'channel')))
            .thenReturn(EngineResult.ok);
        await pump(tester);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);

        // The whole rig comes back: exactly the pending-clear channels.
        // Whole-rig recovery is the repository's: the group, else each
        // restore point on its own.
        verify(() => repository.undoClearAll()).called(1);
        verifyNever(() => repository.undo(channel: any(named: 'channel')));
        verifyNever(() => repository.undo(channel: 1));
      },
    );

    testWidgets(
      'Cmd/Ctrl+Shift+C is inert when no clear restore point is pending',
      (tester) async {
        seed(
          const LooperState(
            tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
          ),
        );
        when(() => repository.undo(channel: any(named: 'channel')))
            .thenReturn(EngineResult.ok);
        await pump(tester);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);

        verifyNever(() => repository.undo(channel: any(named: 'channel')));
      },
    );
  });

  group('undo-clear-all toast', () {
    testWidgets(
      'a clear-all raises a toast whose action restores the whole rig',
      (tester) async {
        seed(
          const LooperState(
            tracks: [
              Track(
                state: TrackState.playing,
                lengthFrames: 48000,
                clearRestore: true,
              ),
            ],
          ),
        );
        when(() => repository.undo(channel: any(named: 'channel')))
            .thenReturn(EngineResult.ok);
        await pump(tester);

        // Every surface's clear-all lands in ControlCubit.clearAll, which
        // fires the cue the view listens for; the message fades in.
        control.clearAll();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byKey(const Key('notice_bar_${AppNoticeId.undoClearAll}')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key(AppNoticeId.undoClearAllAction)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        // Undo restores the rig and takes its own message down.
        verify(() => repository.undoClearAll()).called(1);
        expect(notices.state.message, isNull);
      },
    );

    group('ends once the clear can no longer be undone (#1642)', () {
      const playing = Track(state: TrackState.playing, lengthFrames: 48000);
      const connected = EngineStatus(isConnected: true);
      late StreamController<LooperState> engine;

      // The engine's word after each call, through the bloc as the app has
      // it: a clear-all leaves an undoable group behind.
      void report(LooperState state) {
        when(() => repository.state).thenReturn(state);
        engine.add(state);
      }

      Future<void> clearAllOnTheStage(WidgetTester tester) async {
        engine = StreamController<LooperState>.broadcast();
        addTearDown(engine.close);
        const before = LooperState(status: connected, tracks: [playing]);
        when(() => repository.state).thenReturn(before);
        whenListen(bloc, engine.stream, initialState: before);
        when(() => repository.clearAll(any())).thenAnswer((_) {
          report(
            const LooperState(
              status: connected,
              undoableClear: UndoableClear.all,
              tracks: [Track(clearRestore: true)],
            ),
          );
          return EngineResult.ok;
        });
        pedalLink.hello();
        await pump(tester, standing: true);
        control.clearAll();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(notices.state.message?.notice.id, AppNoticeId.undoClearAll);
      }

      Future<void> tap(WidgetTester tester, PedalButton button) async {
        pedalLink.press(button, down: true);
        await tester.pump(const Duration(milliseconds: 50));
        pedalLink.press(button, down: false);
        // The pedal events arrive on a real stream; let them land.
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
      }

      testWidgets('an Undo pedal press takes it down', (tester) async {
        when(() => repository.undo(channel: any(named: 'channel')))
            .thenAnswer((_) {
              report(const LooperState(status: connected, tracks: [playing]));
              return EngineResult.ok;
            });
        await clearAllOnTheStage(tester);

        await tap(tester, PedalButton.undo);

        verify(() => repository.undo()).called(1);
        expect(notices.state.message, isNull);
        await tester.pump(const Duration(seconds: 10));
      });

      testWidgets('a new take that retires the restore takes it down', (
        tester,
      ) async {
        await clearAllOnTheStage(tester);

        // A take on the cleared track: the engine retires its restore
        // point, and the group with it.
        report(
          const LooperState(
            status: connected,
            tracks: [Track(state: TrackState.recording)],
          ),
        );
        await tester.pump();

        expect(notices.state.message, isNull);
        await tester.pump(const Duration(seconds: 10));
      });

      testWidgets('its own Undo still restores the rig', (tester) async {
        when(() => repository.undoClearAll()).thenAnswer((_) {
          report(const LooperState(status: connected, tracks: [playing]));
          return EngineResult.ok;
        });
        await clearAllOnTheStage(tester);

        await tester.tap(find.byKey(const Key(AppNoticeId.undoClearAllAction)));
        await tester.pump();

        verify(() => repository.undoClearAll()).called(1);
        expect(notices.state.message, isNull);
        await tester.pump(const Duration(seconds: 10));
      });
    });

    testWidgets('one refused while a session opens says why (SEG-294)', (
      tester,
    ) async {
      seed(
        const LooperState(
          tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
        ),
      );
      await pump(tester);
      fxPersistence.reserveSessionLoad();

      control.clearAll();
      await tester.pump();

      expect(
        said.titles,
        contains('A session is opening. Try again when it has opened.'),
      );
      verifyNever(() => repository.clearAll(any()));
      notices.clear(AppNoticeId.assignedActionRefused);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('an empty-rig clear-all shows no toast', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);

      // Nothing to restore, so clearAll never fires the cue — no toast, no
      // lingering timer.
      control.clearAll();
      await tester.pumpAndSettle();

      expect(said.shown, isEmpty);
    });
  });

  group('rebuild scope', () {
    // The whole point of #646: a level tick must not rebuild the console.
    // `TracksView.build` creates this GestureDetector fresh every run (it
    // carries closures, so it is never const-canonicalised), which makes widget
    // identity an honest rebuild detector: the same instance across a pump
    // means the method did not re-run.
    //
    // The probe is the keyed detector rather than `TracksToolbar`, which went
    // with the desktop build -- and the console is the build whose frame
    // budget prompted this guard in the first place.
    late StreamController<LooperState> states;

    setUp(() => states = StreamController<LooperState>.broadcast());
    tearDown(() => states.close());

    void seedStream(LooperState initial) {
      when(() => bloc.state).thenReturn(initial);
      when(() => repository.state).thenReturn(initial);
      whenListen(bloc, states.stream, initialState: initial);
    }

    const barTempo = TransportState(
      tempoSource: TempoSource.manual,
      tempoBpm: 120,
    );

    for (final change in [
      (
        name: 'completed duration',
        transport: barTempo,
        length: 288000,
        rate: 48000,
        bars: '3',
      ),
      (
        name: 'established master grid',
        transport: const TransportState(
          masterLengthFrames: 240000,
          loopBars: 5,
        ),
        length: 192000,
        rate: 48000,
        bars: '4',
      ),
      (
        name: 'tempo',
        transport: const TransportState(
          tempoSource: TempoSource.manual,
          tempoBpm: 60,
        ),
        length: 192000,
        rate: 48000,
        bars: '1',
      ),
      (
        name: 'time signature',
        transport: const TransportState(
          tempoSource: TempoSource.manual,
          tempoBpm: 120,
          tsNum: 2,
        ),
        length: 192000,
        rate: 48000,
        bars: '4',
      ),
      (
        name: 'sample rate',
        transport: barTempo,
        length: 192000,
        rate: 96000,
        bars: '1',
      ),
      (
        name: 'unavailable sample rate',
        transport: barTempo,
        length: 192000,
        rate: 0,
        bars: '—',
      ),
      (
        name: 'unavailable tempo',
        transport: const TransportState(),
        length: 192000,
        rate: 48000,
        bars: '—',
      ),
      // A bar and a half reads in its whole beats (#1168): 6 of 24000.
      (
        name: 'whole beats, fractional bars',
        transport: barTempo,
        length: 144000,
        rate: 48000,
        bars: '6',
      ),
      (
        name: 'fractional duration',
        transport: barTempo,
        length: 150000,
        rate: 48000,
        bars: '—',
      ),
    ]) {
      testWidgets('changing ${change.name} updates the visible bar count', (
        tester,
      ) async {
        seedStream(
          const LooperState(
            transport: barTempo,
            tracks: [Track(state: TrackState.playing, lengthFrames: 192000)],
            status: EngineStatus(sampleRate: 48000),
          ),
        );
        await pump(tester);
        final bars = find.byKey(const Key('tracks_bars_0'));
        expect(
          find.descendant(of: bars, matching: find.text('2')),
          findsOneWidget,
        );

        final next = LooperState(
          transport: change.transport,
          tracks: [
            Track(state: TrackState.playing, lengthFrames: change.length),
          ],
          status: EngineStatus(sampleRate: change.rate),
        );
        when(() => bloc.state).thenReturn(next);
        states.add(next);
        await tester.pump();

        expect(
          find.descendant(of: bars, matching: find.text(change.bars)),
          findsOneWidget,
        );
      });
    }

    testWidgets('a growing take does not rebuild chrome or sibling columns', (
      tester,
    ) async {
      const sibling = Track(
        channel: 1,
        state: TrackState.playing,
        lengthFrames: 96000,
      );
      seedStream(
        const LooperState(
          transport: barTempo,
          tracks: [
            Track(state: TrackState.recording, lengthFrames: 96000),
            sibling,
          ],
          status: EngineStatus(sampleRate: 48000),
        ),
      );
      await pump(tester);
      final chrome = tester.widget<GestureDetector>(_chromeProbe);
      final other = tester.widget<TrackColumn>(_column(1));
      const next = LooperState(
        transport: barTempo,
        tracks: [
          Track(state: TrackState.recording, lengthFrames: 192000),
          sibling,
        ],
        status: EngineStatus(sampleRate: 48000),
      );
      when(() => bloc.state).thenReturn(next);
      states.add(next);
      await tester.pump();

      expect(
        identical(chrome, tester.widget<GestureDetector>(_chromeProbe)),
        isTrue,
      );
      expect(identical(other, tester.widget<TrackColumn>(_column(1))), isTrue);
      // The growing length is no count: the slot counts the take from its
      // capture on the playheads instead (#1936).
      expect(find.byKey(const Key('tracks_capture_0')), findsOneWidget);
      expect(find.byKey(const Key('tracks_bars_0')), findsNothing);
    });

    testWidgets('a level-only change does not rebuild the chrome', (
      tester,
    ) async {
      const quiet = LooperState(
        tracks: [Track(), Track(channel: 1)],
        status: EngineStatus(isConnected: true),
      );
      seedStream(quiet);
      await pump(tester);

      final before = tester.widget<GestureDetector>(_chromeProbe);

      // Exactly what a moving meter emits: new levels on the meter stream,
      // and nothing at all on the looper state (#1301).
      setLevels(
        const MeterLevels(
          tracks: [TrackLevels(peak: 0.9), TrackLevels(peak: 0.6)],
        ),
      );
      await tester.pump();

      expect(
        identical(before, tester.widget<GestureDetector>(_chromeProbe)),
        isTrue,
        reason:
            'a meter tick rebuilt TracksView -- the selector is leaking '
            'live audio fields (see #646)',
      );
    });

    testWidgets('a level-only change rebuilds no column, only the bar', (
      tester,
    ) async {
      // One level deeper than the chrome guard above, and the half #832 did
      // not deliver while the transport ran: a moving level must not rebuild
      // the ~250-line tile around it either. `_TrackSlot` creates its
      // TrackColumn fresh on every run, so widget identity is an honest
      // rebuild detector here too.
      const quiet = LooperState(
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 96000),
          Track(channel: 1, state: TrackState.playing, lengthFrames: 96000),
        ],
        status: EngineStatus(isConnected: true),
      );
      seedStream(quiet);
      await pump(tester);

      final before = tester.widget<TrackColumn>(_column(0));
      final other = tester.widget<TrackColumn>(_column(1));

      setLevels(const MeterLevels(tracks: [TrackLevels(peak: 0.9)]));
      await tester.pump();
      await tester.pump();

      expect(
        identical(other, tester.widget<TrackColumn>(_column(1))),
        isTrue,
        reason:
            "track 0's meter tick rebuilt track 1's column -- a per-track "
            'field is leaking into every column (see #646)',
      );
      expect(
        identical(before, tester.widget<TrackColumn>(_column(0))),
        isTrue,
        reason:
            "track 0's own column rebuilt for a level -- the slot is still "
            'comparing the whole Track instead of its steady slice',
      );
      // ...and the level still got through, to the one widget that draws it.
      expect(
        tester
            .widget<PeakMeterBar>(
              find.descendant(
                of: find.byKey(const Key('tracks_tile_0')),
                matching: find.byType(PeakMeterBar),
              ),
            )
            .peak,
        closeTo(0.9, 0.01),
      );
    });

    for (final change in [
      (
        name: 'content',
        before: const Track(state: TrackState.recording),
        after: const Track(state: TrackState.recording, lengthFrames: 1),
      ),
      (
        name: 'recording state',
        before: const Track(),
        after: const Track(state: TrackState.recording),
      ),
      (
        name: 'recording length',
        before: const Track(state: TrackState.recording, lengthFrames: 1),
        after: const Track(state: TrackState.recording, lengthFrames: 2),
      ),
      (name: 'mute', before: const Track(), after: const Track(muted: true)),
      (
        name: 'input routing',
        before: const Track(),
        after: const Track(inputMask: 0x2),
      ),
      (
        name: 'output routing',
        before: const Track(),
        after: const Track(outputMask: 0x4),
      ),
      (
        name: 'FX',
        before: const Track(),
        after: Track(effects: [BuiltInEffect(type: TrackEffectType.drive)]),
      ),
    ]) {
      testWidgets('a ${change.name} change updates only its column', (
        tester,
      ) async {
        // Keep the global active-transport chrome steady while track 0 changes.
        const otherTrack = Track(
          channel: 1,
          state: TrackState.playing,
          lengthFrames: 96000,
        );
        seedStream(LooperState(tracks: [change.before, otherTrack]));
        await pump(tester);
        final before = tester.widget<TrackColumn>(_column(0));
        final other = tester.widget<TrackColumn>(_column(1));

        final next = LooperState(tracks: [change.after, otherTrack]);
        when(() => bloc.state).thenReturn(next);
        states.add(next);
        await tester.pump();

        final updated = tester.widget<TrackColumn>(_column(0));
        expect(identical(before, updated), isFalse);
        expect(updated.track, change.after);
        expect(
          identical(other, tester.widget<TrackColumn>(_column(1))),
          isTrue,
        );
        final meter = tester.widget<PeakMeterBar>(
          find.descendant(of: _column(0), matching: find.byType(PeakMeterBar)),
        );
        // A capturing track, and the selected empty one (channel 0 here),
        // meter their input, which shows whatever the track holds (#1936).
        final followsInput =
            change.after.isCapturing || change.after.state == TrackState.empty;
        expect(meter.hasContent, change.after.hasContent || followsInput);
      });
    }

    testWidgets('a structural change still rebuilds the chrome', (
      tester,
    ) async {
      const connected = LooperState(
        tracks: [Track()],
        status: EngineStatus(isConnected: true),
      );
      seedStream(connected);
      await pump(tester);

      final before = tester.widget<GestureDetector>(_chromeProbe);

      // A track joining the rig is exactly the kind of change the chrome
      // exists to show: it must get through the selector.
      const grown = LooperState(
        tracks: [Track(), Track(channel: 1)],
        status: EngineStatus(isConnected: true),
      );
      when(() => bloc.state).thenReturn(grown);
      states.add(grown);
      await tester.pump();

      expect(
        identical(before, tester.widget<GestureDetector>(_chromeProbe)),
        isFalse,
        reason: 'the selector swallowed a structural change',
      );
    });
  });

  group('track views (SEG-229)', () {
    testWidgets('a touch on a column dims it at once, eases back, and '
        'selects the track (rule 10)', (tester) async {
      seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
      await pump(tester);
      final dim = find.descendant(
        of: find.byKey(const Key('tracks_column_1')),
        matching: find.byType(FadeTransition),
      );
      double opacity() =>
          tester.widget<FadeTransition>(dim.first).opacity.value;

      final finger = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('tracks_tile_1'))),
      );
      await tester.pump();
      expect(opacity(), PressDim.pressedOpacity);
      await finger.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(opacity(), 1);
      expect(control.state.cursor, 1);
    });

    const rig = LooperState(
      tracks: [
        Track(state: TrackState.playing, lengthFrames: 48000),
        Track(channel: 1, state: TrackState.overdubbing, lengthFrames: 48000),
        Track(channel: 2),
        Track(channel: 3, state: TrackState.stopped, lengthFrames: 48000),
      ],
    );

    testWidgets('Meters is the default: segments, counts and the well', (
      tester,
    ) async {
      seed(rig);
      await pump(tester);
      expect(find.byType(TrackBarSegments), findsNWidgets(4));
      expect(find.byType(TrackPeakMeter), findsNWidgets(4));
      expect(find.byKey(const Key('tracks_ring_0')), findsNothing);
      // An empty track says so in its well.
      expect(find.text('Empty'), findsOneWidget);
    });

    testWidgets('Rings draws a ring per track and no meter', (tester) async {
      seed(rig);
      await appearance.choose(
        appearance.state.copyWith(trackView: TrackView.rings),
      );
      await pump(tester);
      for (var channel = 0; channel < 4; channel++) {
        expect(find.byKey(Key('tracks_ring_$channel')), findsOneWidget);
      }
      expect(find.byType(TrackPeakMeter), findsNothing);
    });

    testWidgets('Waves draws the waveform of each recorded track', (
      tester,
    ) async {
      seed(rig);
      await appearance.choose(
        appearance.state.copyWith(trackView: TrackView.waves),
      );
      await pump(tester);
      expect(find.byKey(const Key('wave_waveform_0')), findsOneWidget);
      expect(find.byKey(const Key('wave_waveform_2')), findsNothing);
      expect(find.byType(TrackPeakMeter), findsNothing);
    });

    for (final view in TrackView.values) {
      testWidgets("a tap in Mute mutes as the track's pedal does, in "
          '${view.name}', (tester) async {
        when(() => repository.trackMuted(0)).thenReturn(false);
        when(() => repository.setMute(muted: true)).thenReturn(EngineResult.ok);
        seed(rig);
        await appearance.choose(appearance.state.copyWith(trackView: view));
        await pump(tester);
        control.setMode(InteractionMode.mute);
        await tester.pumpAndSettle();
        // Track 1 plays; track 2 is still capturing and track 3 is empty.
        expect(find.text('Mute'), findsOneWidget);
        await tester.tap(find.byKey(const Key('tracks_tile_0')));
        await tester.pumpAndSettle();
        verify(() => repository.setMute(muted: true)).called(1);
      });
    }

    testWidgets('a stopped column says Stopped in its well', (tester) async {
      seed(rig);
      await pump(tester);
      expect(
        find.descendant(
          of: find.byKey(const Key('tracks_stopped_3')),
          matching: find.text('Stopped'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('tracks_stopped_0')), findsNothing);
    });

    testWidgets('a muted track wears the Unmute square in Record mode too', (
      tester,
    ) async {
      seed(
        const LooperState(
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 48000, muted: true),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ],
        ),
      );
      await pump(tester);
      expect(find.byKey(const Key('tracks_mute_0')), findsOneWidget);
      expect(find.byKey(const Key('tracks_mute_1')), findsNothing);
      expect(find.bySemanticsLabel(RegExp('^Unmute ')), findsOneWidget);
      await tester.tap(find.byKey(const Key('tracks_mute_0')));
      verify(() => bloc.add(const LooperMuteToggled(0))).called(1);
    });

    testWidgets('a track that plays in reverse wears REV, and its tile says '
        'so (SEG-143)', (tester) async {
      seed(
        const LooperState(
          tracks: [
            Track(
              state: TrackState.playing,
              lengthFrames: 48000,
              reversed: true,
            ),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
          ],
        ),
      );
      await pump(tester);
      expect(find.text('REV'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('tracks_column_0')),
          matching: find.byType(ReverseMark),
        ),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel(RegExp('Reverse')), findsOneWidget);
    });

    testWidgets('a Song names the pedal action on a column that is not '
        'select', (tester) async {
      seed(
        const LooperState(
          transport: TransportState(looperMode: LooperMode.song),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 48000),
            Track(channel: 2),
          ],
        ),
      );
      await pump(tester);
      expect(find.byKey(const Key('tracks_verb_0')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const Key('tracks_verb_1')),
          matching: find.text('Play next'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('tracks_verb_2')),
          matching: find.text('Record'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('an overdubbing column takes the amber edge', (tester) async {
      seed(rig);
      await pump(tester);
      final frame = tester.widget<Container>(
        find
            .descendant(
              of: find.byKey(const Key('tracks_column_1')),
              matching: find.byType(Container),
            )
            .first,
      );
      final edge = (frame.decoration! as BoxDecoration).border! as Border;
      expect(edge.top.color, StagePalette.standard.overdub);
      expect(edge.top.width, 3);
    });
  });

  group('the session name opens Save, Save as… and Rename (SEG-193)', () {
    Finder key(String name) => find.byKey(Key(name));

    const evening = SessionSummary(id: 's-1', name: 'Evening loop');
    const night = SessionSummary(id: 's-2', name: 'Night set');
    const saved = SessionState(
      currentSessionId: 's-1',
      currentSessionName: 'Evening loop',
      sessions: [evening, night],
    );
    const unsaved = SessionState(sessions: [evening, night]);
    late StreamController<SessionState> states;

    /// Sets the session on screen.
    Future<void> show(WidgetTester tester, SessionState state) async {
      states.add(state);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
    }

    Future<void> start(
      WidgetTester tester, {
      SessionState state = saved,
      Locale? locale,
      List<NavigatorObserver> observers = const [],
    }) async {
      states = StreamController<SessionState>.broadcast(sync: true);
      addTearDown(states.close);
      whenListen(session, states.stream, initialState: state);
      when(() => session.renameSession(any(), any())).thenAnswer((_) async {});
      seed(const LooperState(tracks: [Track()]));
      await pump(tester, locale: locale, navigatorObservers: observers);
    }

    Future<void> open(WidgetTester tester) async {
      await tester.tap(key('stage_session_name'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
    }

    Future<void> choose(WidgetTester tester, String action) async {
      await open(tester);
      await tester.tap(key('stage_session_$action'));
      await tester.pumpAndSettle();
    }

    Future<void> type(WidgetTester tester, String text) async {
      for (var i = 0; i < 20; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      }
      for (final character in text.split('')) {
        await tester.sendKeyEvent(
          LogicalKeyboardKey.keyA,
          character: character,
        );
      }
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
    }

    String nameIn(WidgetTester tester) =>
        tester.widget<AppText>(key('stage_session_name')).data!;

    double markOf(WidgetTester tester, String name) => tester
        .widget<AnimatedOpacity>(
          find.ancestor(of: key(name), matching: find.byType(AnimatedOpacity)),
        )
        .opacity;

    testWidgets('it opens under the name, over the stage, with no route', (
      tester,
    ) async {
      final pushed = <Route<dynamic>>[];
      await start(tester, observers: [_PushObserver(pushed.add)]);
      pushed.clear();
      expect(key('stage_session_menu'), findsNothing);
      await open(tester);

      expect(pushed, isEmpty);
      final menu = tester.getRect(key('stage_session_menu'));
      final band = tester.getRect(key('stage_top_bar'));
      expect(menu.left, tester.getRect(key('stage_session_name')).left);
      // Clear of the band, where a message that needs an answer stands.
      expect(menu.top, greaterThan(band.bottom));
      expect(key('stage_track_run'), findsOneWidget);
      for (final label in ['Save', 'Save as…', 'Rename']) {
        expect(find.text(label), findsOneWidget);
      }
    });

    testWidgets('the name, a tap outside and Lock close it', (tester) async {
      await start(tester);
      final ways = <Future<void> Function()>[
        () => tester.tap(key('stage_session_name')),
        () => tester.tapAt(const Offset(1500, 900)),
        () async =>
            tester.element(key('stage_top_bar')).read<StageLockCubit>().lock(),
      ];
      for (final close in ways) {
        await open(tester);
        expect(key('stage_session_menu'), findsOneWidget);
        await close();
        await tester.pumpAndSettle();
        expect(key('stage_session_menu'), findsNothing);
      }
      verifyNever(session.save);
    });

    testWidgets('another panel takes its place', (tester) async {
      await start(tester);
      await open(tester);
      await tester.tap(key('stage_band_tempo'));
      await tester.pumpAndSettle();
      expect(key('stage_session_menu'), findsNothing);
      expect(key('stage_tempo_panel'), findsOneWidget);
    });

    testWidgets('a locked stage does not open it, by touch or by key', (
      tester,
    ) async {
      await start(tester);
      tester.element(key('stage_top_bar')).read<StageLockCubit>().lock();
      await tester.pumpAndSettle();
      await tester.tap(key('stage_session_name'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(key('stage_session_menu'), findsNothing);
      Actions.invoke(
        tester.element(key('stage_session_button')),
        const ActivateIntent(),
      );
      await tester.pumpAndSettle();
      expect(key('stage_session_menu'), findsNothing);
    });

    for (final (name, state) in [('saved', saved), ('unsaved', unsaved)]) {
      testWidgets('Save saves at once and closes it ($name)', (tester) async {
        await start(tester, state: state);
        await open(tester);
        await tester.tap(key('stage_session_save'));
        // A second tap while it closes.
        await tester.tap(key('stage_session_save'), warnIfMissed: false);
        await tester.pumpAndSettle();
        verify(session.save).called(1);
        expect(key('stage_session_menu'), findsNothing);
        expect(key('console_rename_sheet'), findsNothing);
      });
    }

    testWidgets('a save says one message, and no session reads Unsaved', (
      tester,
    ) async {
      await start(tester, state: unsaved);
      when(() => repository.holdsBounce).thenReturn(false);
      expect(nameIn(tester), 'Unsaved');
      expect(markOf(tester, 'stage_session_edited'), 0);
      when(session.save).thenAnswer((_) async {
        states
          ..add(unsaved.copyWith(status: SessionStatus.working))
          ..add(
            saved.copyWith(
              status: SessionStatus.success,
              outcome: SessionOutcome.savedAs,
            ),
          );
      });
      await open(tester);
      await tester.tap(key('stage_session_save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Saved as Evening loop'), findsOneWidget);
      expect(nameIn(tester), 'Evening loop');
      await tester.pumpAndSettle(const Duration(seconds: 1));
    });

    testWidgets('Save as asks for a name and saves under it', (tester) async {
      await start(tester);
      await choose(tester, 'save_as');
      expect(key('console_rename_sheet'), findsOneWidget);
      await type(tester, 'Bridge');
      verify(() => session.saveAs('Bridge')).called(1);
      expect(key('console_rename_sheet'), findsNothing);
      expect(key('stage_session_name'), findsOneWidget);
    });

    testWidgets('Rename starts from the name and renames the open session', (
      tester,
    ) async {
      await start(tester);
      await choose(tester, 'rename');
      expect(
        tester.widget<Text>(key('console_rename_field')).data,
        contains('Evening loop'),
      );
      await type(tester, 'Morning loop');
      verify(() => session.renameSession('s-1', 'Morning loop')).called(1);
      verifyNever(() => session.saveAs(any()));
    });

    testWidgets('Rename on a session that was never saved saves it under the '
        'name', (tester) async {
      await start(tester, state: unsaved);
      await choose(tester, 'rename');
      await type(tester, 'Bridge');
      verify(() => session.saveAs('Bridge')).called(1);
      verifyNever(() => session.renameSession(any(), any()));
    });

    for (final action in ['save_as', 'rename']) {
      testWidgets('an empty name and a taken one are refused in the sheet '
          '($action)', (tester) async {
        await start(tester);
        await choose(tester, action);
        await type(tester, '');
        expect(key('console_rename_sheet'), findsOneWidget);
        await type(tester, 'Night set');
        expect(key('console_rename_sheet'), findsOneWidget);
        expect(
          find.text('A session named “Night set” already exists.'),
          findsOneWidget,
        );
        verifyNever(() => session.saveAs(any()));
        verifyNever(() => session.renameSession(any(), any()));
      });
    }

    testWidgets('a Save as that fails says so in the sheet only', (
      tester,
    ) async {
      await start(tester);
      when(() => session.saveAs(any())).thenAnswer((_) async {
        states
          ..add(saved.copyWith(status: SessionStatus.working))
          ..add(
            saved.copyWith(
              status: SessionStatus.failure,
              error: SessionError.saveFailed,
            ),
          );
      });
      await choose(tester, 'save_as');
      await type(tester, 'Bridge');
      expect(key('console_rename_error'), findsOneWidget);
      expect(notices.state.message, isNull);
    });

    for (final action in ['save_as', 'rename']) {
      testWidgets('one that fails after its sheet was closed is said in the '
          'band ($action)', (tester) async {
        await start(tester);
        final written = Completer<void>();
        Future<void> fail(Invocation _) async {
          states.add(saved.copyWith(status: SessionStatus.working));
          await written.future;
          states.add(
            saved.copyWith(
              status: SessionStatus.failure,
              error: SessionError.saveFailed,
            ),
          );
        }

        when(() => session.saveAs(any())).thenAnswer(fail);
        when(() => session.renameSession(any(), any())).thenAnswer(fail);
        await choose(tester, action);
        await type(tester, 'Bridge');
        expect(key('console_rename_sheet'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(key('console_rename_sheet'), findsNothing);

        written.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(notices.state.message?.notice.id, AppNoticeId.session);
        await tester.pumpAndSettle(const Duration(seconds: 1));
      });
    }

    testWidgets('an edit marks the name and moves nothing; a save takes the '
        'mark away', (tester) async {
      await start(tester);
      expect(markOf(tester, 'stage_session_edited'), 0);
      expect(markOf(tester, 'stage_session_edited_word'), 0);
      final name = tester.getRect(key('stage_session_name'));
      final menu = tester.getRect(key('stage_menu_button'));

      await show(tester, saved.copyWith(edited: true));
      expect(markOf(tester, 'stage_session_edited'), 1);
      expect(markOf(tester, 'stage_session_edited_word'), 1);
      expect(tester.getRect(key('stage_session_name')), name);
      expect(tester.getRect(key('stage_menu_button')), menu);
      expect(
        tester.getCenter(key('stage_session_edited_word')).dy,
        moreOrLessEquals(
          tester.getCenter(key('stage_session_edited')).dy,
          epsilon: 1,
        ),
      );
      // The foot mode's chip lifts the name, and the word with it.
      control.setMode(InteractionMode.mute);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        tester.getCenter(key('stage_session_edited_word')).dy,
        moreOrLessEquals(
          tester.getCenter(key('stage_session_edited')).dy,
          epsilon: 1,
        ),
      );
      control.setMode(InteractionMode.record);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.bySemanticsLabel('Session: Evening loop, edited'), findsOne);

      await show(tester, saved.copyWith(edited: false));
      expect(markOf(tester, 'stage_session_edited'), 0);
      expect(find.bySemanticsLabel('Session: Evening loop'), findsOne);
    });

    testWidgets('a New session that is not on disk yet is marked', (
      tester,
    ) async {
      await start(
        tester,
        state: const SessionState(
          currentSessionId: 's-9',
          currentSessionName: 'New session 9',
          sessions: [evening],
        ),
      );
      expect(markOf(tester, 'stage_session_edited'), 1);
    });

    testWidgets('a long name keeps the dot and leaves the word out where it '
        'does not fit', (tester) async {
      final long = 'A very long session name for the band ' * 4;
      final state = SessionState(
        currentSessionId: 's-1',
        currentSessionName: long,
        sessions: [SessionSummary(id: 's-1', name: long)],
      );
      await start(tester, state: state, locale: const Locale('es'));
      final name = tester.getRect(key('stage_session_name'));
      notices.show(Notice(id: 'said', title: (_) => 'A long message ' * 8));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await show(tester, state.copyWith(edited: true));
      expect(tester.takeException(), isNull);
      expect(markOf(tester, 'stage_session_edited'), 1);
      expect(key('stage_session_edited_word'), findsNothing);
      expect(tester.getRect(key('stage_session_name')), name);
      await tester.pumpAndSettle(const Duration(seconds: 1));
    });

    for (final (locale, warned) in const [
      (Locale('en'), false),
      (Locale('en'), true),
      (Locale('es'), false),
      (Locale('es'), true),
    ]) {
      testWidgets('beside every readout in the narrowest band the name gives '
          'up its dot and chevron first (${locale.languageCode}, warnings '
          '$warned)', (tester) async {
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
        states = StreamController<SessionState>.broadcast(sync: true);
        addTearDown(states.close);
        whenListen(
          session,
          states.stream,
          initialState: saved.copyWith(edited: true),
        );
        seed(
          const LooperState(
            transport: TransportState(
              tempoBpm: 124,
              tempoSource: TempoSource.external,
              clock: ClockStatus(state: ClockState.synced, bpm: 124),
              countingIn: true,
              countInBeatsLeft: 4,
            ),
            tracks: [Track()],
          ),
        );
        await pump(tester, locale: locale, size: const Size(1200, 800));
        for (final readout in [
          'stage_band_clock',
          'stage_count_in',
          'stage_rec_timer',
          'stage_backing_pill',
        ]) {
          expect(key(readout), findsOneWidget, reason: readout);
        }

        // Of the chevron and the dot, what each wider band shows.
        final shown = <int>[];
        for (var width = 1200.0; width <= 2800; width += 10) {
          tester.view.physicalSize = Size(width, 800);
          await tester.pump();
          // A row wider than its room throws here.
          expect(tester.takeException(), isNull, reason: 'at $width');
          final chevron = tester.any(key('stage_session_chevron'));
          final dot = tester.any(key('stage_session_edited'));
          expect(dot && !chevron, isFalse, reason: 'at $width');
          if (chevron) {
            expect(
              tester.getSize(key('stage_session_name')).width,
              greaterThan(40),
              reason: 'at $width',
            );
          }
          shown.add((chevron ? 1 : 0) + (dot ? 1 : 0));
        }
        expect(shown.toSet(), {0, 1, 2});
        expect(shown, [...shown]..sort());
      });
    }

    testWidgets('it looks for edits while the stage is up', (tester) async {
      await start(tester);
      clearInteractions(session);
      await tester.pump(const Duration(seconds: 3));
      verify(session.followEdits).called(3);
      await tester.pumpWidget(const SizedBox());
      clearInteractions(session);
      await tester.pump(const Duration(seconds: 3));
      verifyNever(session.followEdits);
    });

    testWidgets('the encoder opens it, moves through it and saves', (
      tester,
    ) async {
      await start(tester);
      // The name is a stop of its own.
      final stop = Focus.of(tester.element(key('stage_session_button')))
        ..requestFocus();
      await tester.pump();
      expect(stop.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(key('stage_session_menu'), findsOneWidget);

      BuildContext focused() => FocusManager.instance.primaryFocus!.context!;
      String? within() {
        String? found;
        (focused() as Element).visitAncestorElements((element) {
          final key = element.widget.key;
          if (key is ValueKey<String> &&
              key.value.startsWith('stage_session_')) {
            found = key.value;
            return false;
          }
          return true;
        });
        return found;
      }

      final order = <String?>[];
      for (var turn = 0; turn < 3; turn++) {
        Actions.invoke(focused(), const StageEncoderTurnIntent(1));
        await tester.pump();
        order.add(within());
      }
      expect(order, [
        'stage_session_save',
        'stage_session_save_as',
        'stage_session_rename',
      ]);
      Actions.invoke(focused(), const StageEncoderTurnIntent(-2));
      await tester.pump();
      // After a touch, a press only shows the mark again.
      KnobPointer.touched();
      final finger = await tester.startGesture(
        tester.getTopLeft(key('stage_session_menu')) + const Offset(20, 6),
      );
      await finger.cancel();
      await tester.pump();
      Actions.invoke(focused(), const StageEncoderPressIntent());
      await tester.pump();
      verifyNever(session.save);
      expect(within(), 'stage_session_save');
      Actions.invoke(focused(), const StageEncoderPressIntent());
      await tester.pumpAndSettle();
      verify(session.save).called(1);
    });
  });

  group('the instrument the keyboard plays (SEG-308)', () {
    Instrument played(String name, int slot, {bool layer = false}) =>
        Instrument(
          id: name,
          slot: slot,
          name: name,
          sound: const PatchSound(id: 'piano', params: [50, 50, 50]),
          midi: MidiNoteInput(enabled: true, layer: layer, deviceId: 'kb'),
        );
    setUp(() => seed(const LooperState(tracks: [Track()])));
    Finder key(String name) => find.byKey(Key(name));
    String text(WidgetTester tester, String name) =>
        tester.widget<AppText>(key(name)).data!;

    testWidgets('is not on the band with none', (tester) async {
      await pump(tester);
      expect(key('stage_keyboard_button'), findsNothing);
    });

    testWidgets('is named alone when it is the only one', (tester) async {
      instruments = stageMenuInstruments([played('Bass', 0)]);
      await pump(tester);
      expect(text(tester, 'stage_keyboard_name'), 'Bass');
      expect(text(tester, 'stage_keyboard_place'), 'Keyboard');
      final button = tester.getRect(key('stage_keyboard_button'));
      expect(button.center.dx, 960);
      expect(button.height, 80);
    });

    testWidgets('is chosen in the panel, which stays open until Done', (
      tester,
    ) async {
      instruments = stageMenuInstruments([
        played('Bass', 0),
        played('Lead', 1),
        played('Pads', 2, layer: true),
      ]);
      await pump(tester);
      expect(text(tester, 'stage_keyboard_place'), '1 of 2 · Next: Lead');
      await tester.tap(key('stage_keyboard_button'));
      await tester.pumpAndSettle();
      final panel = tester.getRect(key('stage_keyboard_panel'));
      expect(panel.center.dx, 960);
      expect(panel.size, const Size(700, 640));
      expect(key('stage_keyboard_choice_Pads'), findsNothing);
      expect(find.text('Always on'), findsOneWidget);
      await tester.tap(key('stage_keyboard_choice_Lead'));
      await tester.pumpAndSettle();
      expect(text(tester, 'stage_keyboard_name'), 'Lead');
      expect(text(tester, 'stage_keyboard_place'), '2 of 2 · Next: Bass');
      await tester.tap(key('stage_keyboard_done'));
      await tester.pumpAndSettle();
      expect(key('stage_keyboard_panel'), findsNothing);
    });

    group('after an external press', () {
      late StreamController<ExternalFeedback> feedback;

      // Whether the name fits is measured, so in the faces the console uses.
      setUpAll(loadBundledFonts);

      setUp(() {
        instruments = stageMenuInstruments([
          played('Bass', 0),
          played('Lead', 1),
          played('Pads', 2),
        ]);
      });

      // Listens in the test's own zone, so that a pump delivers the feedback.
      Future<void> pumpListening(WidgetTester tester) async {
        feedback = StreamController<ExternalFeedback>();
        final said = ExternalFeedbackNotices(
          feedback: feedback.stream,
          notices: notices,
          trackNames: () => const ['Drums'],
          rig: () => const ControlRig(),
          fadeUnit: () => FadeUnit.loops,
        );
        addTearDown(() async {
          await said.close();
          await feedback.close();
        });
        await pump(tester);
      }

      Future<void> report(WidgetTester tester, ExternalFeedback event) async {
        feedback.add(event);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      Future<void> press(
        WidgetTester tester, {
        ControlCommand command = ControlCommand.instrumentNext,
        String chooses = 'Lead',
      }) {
        instruments.choose(chooses);
        return report(
          tester,
          ExternalFeedback(
            actions: [ExternalActionResult(CommandAction(command), const [])],
          ),
        );
      }

      double shown(WidgetTester tester) => tester
          .widget<Opacity>(
            find
                .ancestor(
                  of: key('stage_keyboard_button'),
                  matching: find.byType(Opacity),
                )
                .first,
          )
          .opacity;

      const countIn = LooperState(
        transport: TransportState(
          tempoBpm: 120,
          tempoSource: TempoSource.manual,
          countingIn: true,
          countInBeatsLeft: 3,
        ),
        tracks: [Track()],
      );

      const recording = PerformanceRecorderArmed(
        elapsed: Duration(minutes: 3, seconds: 42),
        overrun: false,
      );

      // The backing pill and the REC timer beside the centre: with a count-in
      // too, the instrument's button has no room.
      void fillBand() {
        whenListen(
          performanceRecorder,
          const Stream<PerformanceRecorderState>.empty(),
          initialState: recording,
        );
        backing = stageBacking(
          const BackingCubitState(
            backing: BackingState(
              loaded: BackingItem(digest: 'a', name: 'Backing'),
              player: BackingPlayerState(
                transport: BackingTransport.playing,
                position: 42 * 48000,
                frames: 190 * 48000,
                sampleRate: 48000,
              ),
            ),
          ),
        );
      }

      // The words are up and can be seen: text is found at opacity 0 too.
      Future<void> expectWords(WidgetTester tester) async {
        // What stood there fades out before they fade in.
        for (var frame = 0; frame < 10; frame++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final words = find.text('Next instrument');
        expect(words, findsOneWidget);
        final fades = tester.widgetList<FadeTransition>(
          find.ancestor(of: words, matching: find.byType(FadeTransition)),
        );
        expect(fades, isNotEmpty);
        expect(fades.map((fade) => fade.opacity.value), everyElement(1));
      }

      for (final (command, first, name, place) in [
        (ControlCommand.instrumentNext, 'Bass', 'Lead', '2 of 3 · Next: Pads'),
        (
          ControlCommand.instrumentPrevious,
          'Lead',
          'Bass',
          '1 of 3 · Next: Lead',
        ),
      ]) {
        testWidgets('of ${command.name} is on the band at once, in place of '
            'what a control said before', (tester) async {
          instruments.choose(first);
          await pumpListening(tester);
          await report(
            tester,
            ExternalFeedback(values: {const MasterGainTarget(): 0.5}),
          );
          expect(key('notice_bar_text'), findsOneWidget);
          expect(shown(tester), 0);

          await press(tester, command: command, chooses: name);
          expect(key('notice_bar_text'), findsNothing);
          expect(shown(tester), 1);
          expect(text(tester, 'stage_keyboard_name'), name);
          expect(text(tester, 'stage_keyboard_place'), place);
          await tester.pump(const Duration(seconds: 5));
        });
      }

      testWidgets("is on the band at once, in place of a track's older "
          'message', (tester) async {
        await pumpListening(tester);
        notices.showOnTrack(
          5,
          const Notice(id: 'said', tone: NoticeTone.warning, title: _said),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(shown(tester), 0);

        await press(tester);
        expect(key('notice_bar_text'), findsNothing);
        expect(shown(tester), 1);
        await tester.pump(const Duration(seconds: 10));
      });

      testWidgets('gives way to the words while a must-act message covers its '
          'name', (tester) async {
        await pumpListening(tester);
        notices.raise(
          const Notice(id: 'lost', tone: NoticeTone.critical, title: _said),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        await press(tester);
        await expectWords(tester);
        await tester.pump(const Duration(seconds: 5));
        notices.clear('lost');
        await tester.pump(const Duration(seconds: 1));
      });

      testWidgets("gives way to the words while a foot mode's reason covers "
          'its name', (tester) async {
        seed(
          const LooperState(
            transport: TransportState(looperMode: LooperMode.free),
            tracks: [Track()],
          ),
        );
        await pumpListening(tester);
        control.setMode(InteractionMode.quantize);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(shown(tester), 0);

        await press(tester);
        await expectWords(tester);
        await tester.pump(const Duration(seconds: 5));
      });

      testWidgets('gives way to the words where the band has no room for its '
          'name', (tester) async {
        fillBand();
        seed(countIn);
        await pumpListening(tester);
        expect(key('stage_keyboard_button'), findsNothing);

        await press(tester);
        await expectWords(tester);
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('Next instrument'), findsNothing);
      });

      testWidgets('gives way to the words where the band filled up during an '
          'earlier message', (tester) async {
        fillBand();
        seed(const LooperState(tracks: [Track()]));
        final states = StreamController<LooperState>();
        addTearDown(states.close);
        whenListen(bloc, states.stream, initialState: bloc.state);
        final takes = StreamController<PerformanceRecorderState>();
        addTearDown(takes.close);
        whenListen(
          performanceRecorder,
          takes.stream,
          initialState: const PerformanceRecorderIdle(),
        );
        await pumpListening(tester);
        expect(key('stage_keyboard_button'), findsOneWidget);
        await report(
          tester,
          ExternalFeedback(values: {const MasterGainTarget(): 0.5}),
        );
        takes.add(recording);
        states.add(countIn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        await press(tester);
        await expectWords(tester);
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('Next instrument'), findsNothing);
      });
    });

    testWidgets('a message leaves the open panel its keys', (tester) async {
      instruments = stageMenuInstruments([
        played('Bass', 0),
        played('Lead', 1),
      ]);
      await pump(tester);
      await tester.tap(key('stage_keyboard_button'));
      await tester.pumpAndSettle();
      notices.show(
        const Notice(id: 'said', tone: NoticeTone.warning, title: _said),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(key('stage_keyboard_panel'), findsNothing);
      notices.clear('said');
      await tester.pump(const Duration(milliseconds: 400));
    });
  });
}

/// Records every route pushed onto the navigator it observes.
String _said(AppLocalizations l10n) => l10n.librarySaveFailed;

class _PushObserver extends NavigatorObserver {
  new(this.onPush);

  final void Function(Route<dynamic> route) onPush;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      onPush(route);
}
