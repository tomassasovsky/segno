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
import 'package:segno/common/console_surface.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/instruments/cubit/computer_keys_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/cubit/stage_lock_cubit.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/record_timing.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/view/foot_mixer_view.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_page.dart';
import 'package:segno/looper/view/mixer_column.dart';
import 'package:segno/looper/view/stage_backing_panel.dart';
import 'package:segno/looper/view/stage_band_status.dart';
import 'package:segno/looper/view/stage_db_scale.dart';
import 'package:segno/looper/view/stage_lock_layer.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/looper/view/stage_top_bar.dart';
import 'package:segno/looper/view/track_column.dart';
import 'package:segno/looper/view/track_meters.dart';
import 'package:segno/looper/view/wave_track_row.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/session/session.dart';
import 'package:segno/settings/settings.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno/tuner/cubit/tuner_cubit.dart';
import 'package:segno/visualizer/widgets/waveform_view.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/test_log.dart';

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
  late ControlCubit control;
  late LooperRepository repository;
  late SettingsRepository settings;
  late SessionCubit session;
  late InstrumentRepository instruments;
  late MidiDeviceRepository midi;
  late PerformanceRepository performance;
  late FakeAudioEngine performanceEngine;
  // The free room an assigned Record performance sees; null is unknown.
  int? freeBytes;
  late PerformanceRecorderCubit performanceRecorder;
  late BackingCubit backing;
  late BackingMixCubit backingMix;
  late StreamController<MeterLevels> meterLevels;
  late AudioSetupCubit audioSetup;
  late TempoCubit tempo;
  late RecordTimingCubit recordTiming;
  late PedalRepository pedalRepo;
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
    when(() => tempo.setTempo(any())).thenAnswer((_) async {});
    when(() => tempo.setCountInBars(any())).thenAnswer((_) async {});
    when(() => tempo.setClickMode(any())).thenAnswer((_) async {});
    tracks = TracksCubit(settings: settings);
    repository = _MockLooperRepository();
    registerFallbackValue(<FxControlReach>[]);
    when(() => repository.fxReachFits(any())).thenReturn(true);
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
    when(() => repository.inputSetup).thenReturn(const InputSetup.empty());
    when(repository.allMonitors).thenReturn(const {});
    when(() => repository.laneCount(any())).thenReturn(1);
    // The FX-chain announcement reads the repository's remembered intent —
    // the same value the bloc's toggle handler negates.
    when(() => repository.trackChainEnabled(any())).thenReturn(true);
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
    addTearDown(pedalRepo.dispose);
    performanceEngine = FakeAudioEngine();
    freeBytes = null;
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
    final ownedFade = testFadeSettings();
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
      freeSpaceBytes: (_) async => freeBytes,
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
    when(() => session.state).thenReturn(const SessionState());
    when(session.save).thenAnswer((_) async {});
    when(session.refreshSessions).thenAnswer((_) async {});
    when(() => session.saveAs(any())).thenAnswer((_) async {});
    performanceRecorder = _MockPerformanceRecorderCubit();
    backing = stageBacking();
    backingMix = stageBackingMix();
    when(() => performanceRecorder.state)
        .thenReturn(const PerformanceRecorderIdle());
    when(performanceRecorder.toggleArm).thenAnswer((_) async {});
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
        RepositoryProvider<FxChainPersistence>.value(value: fxPersistence),
        // Not the console: Settings shows no Power.
        RepositoryProvider.value(value: const ApplianceHost(isConsole: false)),
        // The catalogue the Effects route waits for.
        BlocProvider(
          create: (_) =>
              FxCatalogueCubit(repository: TestFxCatalogue(), log: silentLog),
        ),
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
                BlocProvider<ControlCubit>.value(value: control),
                BlocProvider<SessionCubit>.value(value: session),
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

  testWidgets(
    'Foot Mixer is distinct from the normal Mixer and pages all inputs',
    (tester) async {
      seed(
        const LooperState(
          status: EngineStatus(inputChannels: 18),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1),
          ],
        ),
      );
      tracks.showView(StageView.mixer);
      await pump(tester);
      control.setMode(InteractionMode.mixer);
      await tester.pump();
      expect(find.byType(FootMixerView), findsOneWidget);
      expect(find.byKey(const Key('stage_mixer_run')), findsNothing);
      await tester.tap(find.text('Inputs'));
      await tester.pump();
      for (var page = 0; page < 4; page++) {
        await tester.tap(find.byKey(const Key('foot_mixer_pedal_bank')));
        await tester.pump();
      }
      expect(find.text('Inputs 17–18'), findsOneWidget);
      expect(control.state.activeBank, 0);
      expect(control.state.cursor, 0);
      expect(control.state.footMixer.domain, FootMixerDomain.inputs);
      await tester.tap(find.byKey(const Key('foot_mixer_exit')));
      await tester.pump();
      expect(find.byType(FootMixerView), findsNothing);
      expect(find.byKey(const Key('stage_mixer_run')), findsOneWidget);
    },
  );

  testWidgets('the strip header stays put between Track and Mixer (#1590 '
      'STG-2)', (tester) async {
    seed(
      const LooperState(
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 48000),
          Track(channel: 1),
        ],
      ),
    );
    await pump(tester);
    // The meta row's first slot is the track number.
    Rect number(String meta) => tester.getRect(
      find
          .descendant(of: find.byKey(Key(meta)), matching: find.text('1'))
          .first,
    );
    final track = number('tracks_meta_0');
    tracks.showView(StageView.mixer);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('tracks_meta_0')), findsNothing);
    expect(number('mixer_meta_0'), track);
  });

  group("a track's message (#1562)", () {
    Notice refused() => Notice(
      id: 'rec',
      tone: NoticeTone.warning,
      title: (_) => 'Recording did not start',
    );

    testWidgets("the Mixer's strip keeps its fader and the bar says it", (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
      tracks.showView(StageView.mixer);
      await pump(tester);
      notices.showOnTrack(1, refused());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('mixer_level_1')), findsOneWidget);
      expect(find.byKey(const Key('track_notice_1')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const Key('stage_top_bar')),
          matching: find.textContaining(
            'Recording did not start',
            findRichText: true,
          ),
        ),
        findsOneWidget,
      );
      notices.clear('rec');
      await tester.pumpAndSettle();
    });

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
      await tester.pumpAndSettle();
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

    testWidgets('Instruments opens the audio routing page', (tester) async {
      expect(
        await pushedBy(tester, 'stage_menu_instruments'),
        segnoAudioRoutingRouteName,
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
    }) => LooperState(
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

    testWidgets('a track with parts picks whose effects it edits; a track '
        'with one part has no picker (FxParts)', (tester) async {
      final edits = await openOn(
        tester,
        rig(lanes: const [Lane(inputChannel: 0), Lane(inputChannel: 1)]),
      );
      expect(find.text('Effects on'), findsOneWidget);
      expect(find.text('Whole track'), findsOneWidget);
      expect(find.text('Part 2'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey(('fx_part', FxTrackPart.part(1)))));
      await settle(tester);
      expect(edits.state.destination?.part, FxTrackPart.part(1));
      edits.dismiss();
      await settle(tester);
    });

    testWidgets('one part, no picker', (tester) async {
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

    testWidgets('an off chain dims its blocks, says it plays dry, and the '
        'encoder push turns it on (FxChainOff)', (tester) async {
      final edits = await openOn(tester, rig(chainOn: false));
      expect(find.byKey(const Key('fx_chain_off_note')), findsOneWidget);
      expect(find.textContaining('plays dry'), findsOneWidget);
      expect(find.byKey(const Key('fx_chain_add')), findsNothing);
      expect(
        tester
            .widget<AnimatedOpacity>(find.byKey(const Key('fx_chain_blocks')))
            .opacity,
        0.4,
      );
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

    testWidgets('All tracks has its own title (FxAllTracks)', (tester) async {
      final edits = await openOn(
        tester,
        rig(),
        destination: const FxDestination.allTracks(),
      );
      expect(find.text('All tracks'), findsWidgets);
      expect(
        find.text('The tracks together, before Main and Monitor'),
        findsOneWidget,
      );
      expect(find.text('Effects on'), findsNothing);
      edits.dismiss();
      await settle(tester);
    });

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

    testWidgets('a long chain stops before Placement and routing, and the '
        'block chosen scrolls into view', (tester) async {
      const big = FxRack(id: 'r8', name: 'Big rack');
      final long = <TrackEffect>[
        for (var i = 0; i < 8; i++)
          BuiltInEffect(type: TrackEffectType.delay, slotId: 'b$i', rack: big),
        BuiltInEffect(type: TrackEffectType.reverb, slotId: 'v1'),
      ];
      final edits = await openOn(tester, rig(effects: long));
      final row = tester.getRect(find.byKey(const Key('fx_chain_scroll')));
      final routing = tester.getRect(find.byKey(const Key('fx_chain_routing')));
      expect(row.right, lessThanOrEqualTo(routing.left));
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

    testWidgets('locked, Menu folds away and Lock is the white square in '
        'its place', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      final before = tester.getRect(key('stage_lock'));
      await tester.tap(key('stage_lock'));
      await tester.pumpAndSettle();
      expect(tester.getRect(key('stage_unlock')), before);
      expect(
        find.bySemanticsLabel('Locked. Hold for one second to unlock.'),
        findsOneWidget,
      );
      expect(find.semantics.byLabel('Menu'), findsNothing);
      // The loop mode stands the board's 24 from the square, past its
      // readout's 6 of press padding.
      expect(
        before.left - tester.getRect(key('stage_band_mode')).right,
        closeTo(24 + 6, 0.01),
      );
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
      // The test font's wide squares widen the pill past the board's 300;
      // the fit test measures it in Inter.
      final pill = tester.getRect(key('stage_unlock'));
      expect(pill.right, square.right);
      expect(pill.width, greaterThanOrEqualTo(StageLockButton.heldWidth));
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
      expect(
        tester.getRect(key('stage_unlock')).width,
        greaterThanOrEqualTo(StageLockButton.heldWidth),
      );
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
      expect(find.byType(SettingsHomePage), findsOneWidget);
    });

    testWidgets('from the foot Mixer', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      control.setMode(InteractionMode.mixer);
      await tester.pump();
      await tester.tap(
        find.descendant(
          of: find.byType(FootMixerView),
          matching: find.text('Settings'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SettingsHomePage), findsOneWidget);
    });
  });

  for (final activation in [
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.space,
  ]) {
    testWidgets(
      'Foot Mixer focused buttons activate with ${activation.debugName}',
      (tester) async {
        seed(const LooperState(tracks: [Track()]));
        await pump(tester);
        control.setMode(InteractionMode.mixer);
        await tester.pump();
        final exit = find.descendant(
          of: find.byKey(const Key('foot_mixer_exit')),
          matching: find.byIcon(Icons.chevron_left),
        );
        Focus.of(tester.element(exit)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(activation);
        await tester.pump();
        expect(control.state.mode, InteractionMode.record);
        control.setMode(InteractionMode.mixer);
        await tester.pump();
        final settingsButton = find.descendant(
          of: find.byType(FootMixerView),
          matching: find.text('Settings'),
        );
        Focus.of(tester.element(settingsButton)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(activation);
        await tester.pumpAndSettle();
        expect(find.byType(SettingsHomePage), findsOneWidget);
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

    testWidgets('the REV marker shows on a reversed recorded track and '
        'remains after leaving Reverse', (tester) async {
      pin(tester);
      seed(
        const LooperState(
          tracks: [
            Track(
              state: TrackState.playing,
              lengthFrames: 48000,
              reversed: true,
            ),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 48000),
            // A stale direction on an empty track never reads as REV.
            Track(channel: 2, reversed: true),
          ],
        ),
      );
      await pump(tester);
      control.setMode(InteractionMode.reverse);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('foot_reverse_view')), findsOneWidget);
      control.setMode(InteractionMode.record);
      await tester.pump();
      await tester.pump();
      // A forward track holds REV's slot with an invisible, unkeyed marker.
      expect(find.byKey(const Key('tracks_reverse_0')), findsOneWidget);
      expect(find.byKey(const Key('tracks_reverse_1')), findsNothing);
      expect(find.byKey(const Key('tracks_meta_2')), findsOneWidget);
      expect(find.byKey(const Key('tracks_reverse_2')), findsNothing);
      expect(
        find.bySemanticsLabel(RegExp('Track plays reversed')),
        findsOneWidget,
      );
    });

    testWidgets('reversing a track moves nothing in its meta row (#1308)', (
      tester,
    ) async {
      pin(tester);
      LooperState rig({required bool reversed}) => LooperState(
        tracks: [
          Track(
            state: TrackState.playing,
            lengthFrames: 48000,
            reversed: reversed,
          ),
        ],
      );
      List<Rect> slots() => slotRects(find.byKey(const Key('tracks_meta_0')));
      seed(rig(reversed: false));
      await pump(tester);
      expect(find.byKey(const Key('tracks_reverse_0')), findsNothing);
      final forward = slots();
      final fx = tester.getRect(find.byKey(const Key('tracks_fx_0')));
      expect(forward, hasLength(4));

      seed(rig(reversed: true));
      await tester.pumpWidget(const SizedBox());
      await pump(tester);
      expect(find.byKey(const Key('tracks_reverse_0')), findsOneWidget);
      expect(slots(), forward);
      expect(tester.getRect(find.byKey(const Key('tracks_fx_0'))), fx);
    });

    for (final locale in const [Locale('en'), Locale('es')]) {
      testWidgets('REV never paints over a long count '
          '(${locale.languageCode}, 128 bars, 12 layers)', (tester) async {
        pin(tester);
        Track long(int channel, {bool reversed = false}) => Track(
          channel: channel,
          state: TrackState.playing,
          lengthFrames: 128000,
          peelDepth: 11,
          reversed: reversed,
        );
        seed(
          LooperState(
            status: const EngineStatus(sampleRate: 48000),
            transport: const TransportState(
              masterLengthFrames: 1000,
              loopBars: 1,
            ),
            tracks: [long(0, reversed: true), long(1), long(2), long(3)],
          ),
        );
        await pump(tester, locale: locale);
        Rect box(String part) =>
            tester.getRect(find.byKey(Key('tracks_${part}_0')));
        expect(find.textContaining('128'), findsWidgets);
        expect(box('reverse').left, greaterThan(box('layers').right));
        expect(box('reverse').right, lessThanOrEqualTo(box('fx').left));
        expect(box('layers').left, greaterThan(box('bars').right));
        expect(tester.takeException(), isNull);
      });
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
    await tester.tap(find.byKey(const Key('foot_custom_pedal_clear')));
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

  for (final lowDisk in [false, true]) {
    testWidgets('an assigned Record performance the rig refuses says why '
        '(lowDisk: $lowDisk)', (tester) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      seed(const LooperState(tracks: [Track()]));
      if (lowDisk) {
        freeBytes = 1;
      } else {
        performanceEngine.perfArmResult = le.EngineResult.invalid;
      }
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
        contains(
          lowDisk
              ? l10n.perfLowDiskBlocked
              : l10n.assignedActionRefused(l10n.actionRecordPerformance),
        ),
      );
      expect(control.state.assignedActionFailure, 1);
      expect(performanceEngine.perfArmCalls, lowDisk ? 0 : 1);
      notices.clear(AppNoticeId.assignedActionRefused);
      await tester.pump(const Duration(seconds: 10));
    });
  }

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

  group('a recording Wave row (#1936)', () {
    Future<void> pumpWave(WidgetTester tester, LooperMeterState state) =>
        tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.neon,
            home: RepositoryProvider<LooperRepository>.value(
              value: repository,
              child: BlocProvider<LooperBloc>.value(
                value: bloc,
                child: Scaffold(
                  body: SizedBox(
                    width: 800,
                    height: 200,
                    child: TrackWaveform(
                      channel: 0,
                      state: state,
                      hasContent: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

    double drawn(WidgetTester tester) =>
        tester.widget<WaveformView>(find.byType(WaveformView)).progress;

    testWidgets('draws no playhead over a take that is still recording', (
      tester,
    ) async {
      seed(const LooperState());
      when(() => repository.playhead).thenReturn(const Playhead(tracks: [0.4]));
      await pumpWave(tester, LooperMeterState.recording);
      expect(drawn(tester), 0);

      await pumpWave(tester, LooperMeterState.playing);
      expect(drawn(tester), 0.4);
    });

    testWidgets("draws the target's bar ruler while recording toward it", (
      tester,
    ) async {
      // 120 BPM at 1 kHz: 2000-frame bars, a 4-bar target.
      seed(
        const LooperState(
          status: EngineStatus(sampleRate: 1000),
          transport: TransportState(
            tempoBpm: 120,
            tempoSource: TempoSource.manual,
          ),
        ),
      );
      when(() => repository.playhead).thenReturn(
        const Playhead(
          captures: [TakeCapture(frames: 3000, targetFrames: 8000)],
        ),
      );
      await pumpWave(tester, LooperMeterState.recording);
      expect(tester.widget<WaveformView>(find.byType(WaveformView)).bars, 4);
    });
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
      final page = route.pageBuilder(
        tester.element(find.byType(TracksView)),
        kAlwaysCompleteAnimation,
        kAlwaysCompleteAnimation,
      ) as LoopSettingsPage;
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
      for (final name in ['Off', 'Recording', 'First take', 'Always']) {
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

    testWidgets('a tempo a MIDI clock sets is locked', (tester) async {
      seed(
        const LooperState(
          transport: TransportState(
            tempoBpm: 84,
            tempoSource: TempoSource.external,
          ),
          tracks: [Track()],
        ),
      );
      await pump(tester);
      await open(tester);

      expect(button(tester, 'stage_tempo_plus').onTap, isNull);
      await tester.tap(key('stage_tempo_plus'), warnIfMissed: false);
      verifyNever(() => tempo.setTempo(any()));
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
    });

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

    testWidgets('the panel goes with the stage when a foot mode takes it', (
      tester,
    ) async {
      seed(const LooperState(transport: manual, tracks: [Track()]));
      await pump(tester);
      await open(tester);

      control.setMode(InteractionMode.mixer);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(key('stage_tempo_panel'), findsNothing);
      control.setMode(InteractionMode.record);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(key('stage_tempo_panel'), findsNothing);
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

  testWidgets('tapping a tile mutes/unmutes that channel in mute mode', (
    tester,
  ) async {
    control.toggleMode(); // record -> mute
    seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
    await pump(tester);

    await tester.tap(find.byKey(const Key('tracks_tile_1')));
    // Mirrors the mute-mode number-key behavior; does not arm recording.
    verify(() => bloc.add(const LooperMuteToggled(1))).called(1);
    verifyNever(() => bloc.add(const LooperRecordPressed(1)));
    // The tap also selects the tapped channel.
    expect(control.state.cursor, 1);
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

    verify(() => bloc.add(const LooperTrackChainToggled(1))).called(1);
    verifyNever(() => bloc.add(const LooperMuteToggled(1)));
    expect(control.state.cursor, 1); // the digit still selects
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
    verifyNever(() => bloc.add(const LooperTrackChainToggled(5)));
    expect(control.state.cursor, 5);
    // Switch 2 on bank A is unbound: its key toggles the track's own chain.
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.pump();
    verify(() => bloc.add(const LooperTrackChainToggled(1))).called(1);
    expect(control.state.footFxFailure, 1);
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
    expect(announcements, contains(l10n.a11yModeRecord));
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
                BlocProvider<ControlCubit>.value(value: control),
              ],
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 200,
                    height: 600,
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

  testWidgets('long-pressing a tile stops that channel', (tester) async {
    seed(const LooperState(tracks: [Track()]));
    await pump(tester);

    await tester.longPress(find.byKey(const Key('tracks_tile_0')));
    verify(() => bloc.add(const LooperStopPressed(0))).called(1);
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
          ),
          tracks: [takeEnding],
        ),
      );
      await pump(tester);
      expect(find.text('Overdub'), findsOneWidget);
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

      await tester.tap(find.byKey(const Key('tracks_queued_1')));
      // The tap reaches the tile underneath, which selects; it never records.
      expect(control.state.cursor, 1);
      verifyNever(() => bloc.add(const LooperRecordPressed(1)));
    });
  });

  group('primary crown', () {
    testWidgets('marks the primary track in every mode, Multi included', (
      tester,
    ) async {
      for (final mode in LooperMode.values) {
        seed(
          LooperState(
            transport: TransportState(looperMode: mode, primaryTrack: 1),
            tracks: const [
              Track(state: TrackState.playing, lengthFrames: 1000),
              Track(channel: 1, state: TrackState.playing, lengthFrames: 1000),
            ],
          ),
        );
        await pump(tester);
        expect(
          find.byKey(const Key('tracks_crown_1')),
          findsOneWidget,
          reason: mode.name,
        );
        expect(
          find.byKey(const Key('tracks_crown_0')),
          findsNothing,
          reason: mode.name,
        );
      }
    });

    testWidgets('an empty session has none', (tester) async {
      seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
      await pump(tester);

      expect(find.byKey(const Key('tracks_crown_0')), findsNothing);
      expect(find.byKey(const Key('tracks_crown_1')), findsNothing);
    });

    testWidgets('selection and bank do not move it', (tester) async {
      seed(
        LooperState(
          transport: const TransportState(primaryTrack: 2),
          tracks: [
            for (var i = 0; i < 8; i++)
              Track(channel: i, state: TrackState.playing, lengthFrames: 1000),
          ],
        ),
      );
      await pump(tester);
      expect(find.byKey(const Key('tracks_crown_2')), findsOneWidget);

      control.selectTrack(0);
      await tester.pump();
      expect(find.byKey(const Key('tracks_crown_2')), findsOneWidget);
      expect(find.byKey(const Key('tracks_crown_0')), findsNothing);

      // Bank B reveals the other four tracks and no second crown.
      control.browseBank(1);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tracks_crown_2')), findsNothing);
      for (var i = 4; i < 8; i++) {
        expect(find.byKey(Key('tracks_crown_$i')), findsNothing);
      }
    });

    testWidgets('is a readout, not a control — tapping it crowns nothing', (
      tester,
    ) async {
      seed(
        const LooperState(
          transport: TransportState(primaryTrack: 0),
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 1000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 1000),
          ],
        ),
      );
      await pump(tester);

      await tester.tap(find.byKey(const Key('tracks_crown_0')));
      await tester.pumpAndSettle();
      verifyNever(() => bloc.add(any(that: isA<LooperCrownPrimaryPressed>())));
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
    expect(await settings.loadTrackName(0), 'GUITAR');
  });

  group('mute-mode visuals', () {
    final looper = AppTheme.neon.extension<LooperTheme>()!;

    // The top and foot colours of the meter's gradient fill in a track tile
    // (SEG-114).
    List<Color> gradientOf(WidgetTester tester, int channel) {
      final fill =
          tester
                  .widget<FractionallySizedBox>(
                    find.descendant(
                      of: find.byKey(Key('tracks_tile_$channel')),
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
            of: find.byKey(Key('tracks_tile_$channel')),
            matching: find.byType(FractionallySizedBox),
          ),
        )
        .heightFactor!;

    testWidgets('a stopped loaded track freezes its last meter level', (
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

      // Stop: the track reports peak 0, but the bar holds its last live fill
      // instead of collapsing.
      current = stopped;
      controller.add(stopped);
      setLevels(const MeterLevels(tracks: [TrackLevels.silent]));
      await tester.pump();
      await tester.pump();
      expect(fillOf(tester, 0), live);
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
          of: find.byKey(const Key('tracks_tile_0')),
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
      // The Looper X's greens while playing.
      expect(gradientOf(tester, 1), const [
        Color(0xFF42E700),
        Color(0xFF217500),
      ]);
    });

    testWidgets('mute mode keeps the meter gradient and the mute-table '
        'progress bar', (tester) async {
      control.toggleMode(); // record -> mute
      seed(const LooperState(tracks: [Track(state: TrackState.playing)]));
      await pump(tester);
      expect(gradientOf(tester, 0), stage(LooperMeterState.playing));
      expect(
        tester
            .widget<TrackProgressBar>(
              find.byKey(const Key('tracks_progress_0')),
            )
            .color,
        looper.meterColor(LooperMeterState.playing, mode: InteractionMode.mute),
      );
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

    testWidgets('the tile uses a 2px ring with selection color', (
      tester,
    ) async {
      control.selectTrack(0);
      seed(
        const LooperState(
          tracks: [
            Track(state: TrackState.recording), // selected + recording
            Track(channel: 1, state: TrackState.playing), // unselected
          ],
        ),
      );
      await pump(tester);

      BorderSide borderSide(int channel) {
        final tile = tester.widget<Container>(
          find
              .ancestor(
                of: find.byKey(Key('tracks_tile_$channel')),
                matching: find.byType(Container),
              )
              .first,
        );
        return ((tile.decoration! as BoxDecoration).border! as Border).top;
      }

      final selectedSide = borderSide(0);
      expect(selectedSide.color, Colors.white);
      expect(selectedSide.width, 2);

      // Unselected: the pen's 2px near-black card stroke (the `card` token),
      // not borderless.
      final unselectedSide = borderSide(1);
      expect(
        unselectedSide.color,
        AppTheme.neon.extension<SurfaceTheme>()!.card,
      );
      expect(unselectedSide.width, 2);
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
    });

    testWidgets('the shared dBFS scales flank the run and line up with the '
        'meters', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);

      final scales = find.byType(StageDbScale);
      expect(scales, findsNWidgets(2));
      final run = tester.getRect(find.byKey(const Key('stage_track_run')));
      final left = tester.getRect(scales.first);
      final right = tester.getRect(scales.last);
      expect(left.right, lessThanOrEqualTo(run.left));
      expect(right.left, greaterThanOrEqualTo(run.right));
      expect(left.top, run.top);
      expect(left.bottom, run.bottom);
    });

    /// Shows the Mixer view.
    Future<void> showMixer(WidgetTester tester) async {
      tracks.showView(StageView.mixer);
      await tester.pumpAndSettle();
    }

    testWidgets('Mute and Solo write the track they are on, and a long press '
        'on Solo clears every one', (tester) async {
      seed(
        const LooperState(
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 1000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 1000),
          ],
        ),
      );
      await pump(tester);
      await showMixer(tester);

      await tester.tap(find.byKey(const Key('mixer_mute_1')));
      await tester.pump();
      verify(() => bloc.add(const LooperMuteToggled(1))).called(1);

      await tester.tap(find.byKey(const Key('mixer_solo_1')));
      await tester.pump();
      verify(() => bloc.add(const LooperTrackSoloToggled(1))).called(1);

      await tester.longPress(find.byKey(const Key('mixer_solo_0')));
      await tester.pump();
      verify(() => bloc.add(const LooperSoloCleared())).called(1);
    });

    testWidgets('every strip carries the FX pair; its bypass switches a '
        'chain only when the track has one', (tester) async {
      seed(
        LooperState(
          tracks: [
            Track(
              state: TrackState.playing,
              lengthFrames: 1000,
              effects: [BuiltInEffect(type: TrackEffectType.delay)],
            ),
            const Track(
              channel: 1,
              state: TrackState.playing,
              lengthFrames: 1000,
            ),
          ],
        ),
      );
      await pump(tester);
      await showMixer(tester);

      for (final channel in [0, 1]) {
        expect(find.byKey(Key('mixer_fx_edit_$channel')), findsOneWidget);
        expect(find.byKey(Key('mixer_fx_$channel')), findsOneWidget);
      }
      // The pen's proportions: edit 97, bypass 50, beside Mute's 102.
      final mute = tester.getSize(find.byKey(const Key('mixer_mute_0'))).width;
      final edit = tester
          .getSize(find.byKey(const Key('mixer_fx_edit_0')))
          .width;
      final bypass = tester.getSize(find.byKey(const Key('mixer_fx_0'))).width;
      expect(edit / mute, closeTo(97 / 102, 0.02));
      expect(bypass / mute, closeTo(50 / 102, 0.02));

      await tester.tap(find.byKey(const Key('mixer_fx_0')));
      await tester.pump();
      verify(() => bloc.add(const LooperTrackChainToggled(0))).called(1);
      // Track 2 has no chain: its bypass is dimmed and switches nothing.
      await tester.tap(find.byKey(const Key('mixer_fx_1')));
      await tester.pump();
      verifyNever(() => bloc.add(const LooperTrackChainToggled(1)));
      Finder dim(String key) => find.descendant(
        of: find.byKey(Key(key)),
        matching: find.byType(Opacity),
      );
      expect(dim('mixer_fx_1'), findsOneWidget);
      expect(dim('mixer_fx_0'), findsNothing);
      expect(dim('mixer_fx_edit_1'), findsNothing, reason: 'edit is always on');
    });

    testWidgets('FX opens the edit panel on that track', (tester) async {
      seed(
        const LooperState(
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 1000),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 1000),
          ],
        ),
      );
      final pushed = <Route<dynamic>>[];
      await pump(tester, navigatorObservers: [_PushObserver(pushed.add)]);
      await showMixer(tester);
      pushed.clear();

      await tester.tap(find.byKey(const Key('mixer_fx_edit_1')));
      await tester.pumpAndSettle();
      expect(pushed, isEmpty);
      expect(
        tester
            .element(find.byType(TracksView))
            .read<StageEditCubit>()
            .state
            .destination,
        const FxDestination.recordedTrack(1),
      );
    });

    testWidgets('the pan bar previews under the finger and commits once, and '
        'a double tap returns the track to the centre', (tester) async {
      seed(
        const LooperState(
          tracks: [Track(state: TrackState.playing, lengthFrames: 1000)],
        ),
      );
      await pump(tester);
      await showMixer(tester);
      final l10n = AppLocalizations.of(tester.element(find.byType(TracksView)));
      String readout() => tester
          .widget<Text>(
            find.descendant(
              of: find.byKey(const Key('mixer_pan_readout_0')),
              matching: find.byType(Text),
            ),
          )
          .data!;
      expect(readout(), l10n.routingPanCenter);

      final bar = find.byKey(const Key('mixer_pan_0'));
      final box = tester.getRect(bar);
      final gesture = await tester.startGesture(
        Offset(box.left + 4, box.center.dy),
      );
      await tester.pump();
      await gesture.moveBy(const Offset(40, 0));
      await tester.pump();
      await gesture.moveTo(Offset(box.left + box.width * 0.9, box.center.dy));
      await tester.pump();
      // The readout follows the finger; nothing is written yet.
      expect(readout(), isNot(l10n.routingPanCenter));
      verifyNever(() => bloc.add(any(that: isA<LooperTrackPanChanged>())));

      await gesture.up();
      await tester.pump();
      final panned = verify(
        () => bloc.add(captureAny(that: isA<LooperTrackPanChanged>())),
      ).captured.cast<LooperTrackPanChanged>();
      expect(panned, hasLength(1));
      expect(panned.single.pan, greaterThan(0));

      await tester.tap(bar);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(bar);
      // Settles the double-tap recogniser's own countdown.
      await tester.pumpAndSettle();
      final centred = verify(
        () => bloc.add(captureAny(that: isA<LooperTrackPanChanged>())),
      ).captured.cast<LooperTrackPanChanged>();
      expect(centred.last.pan, 0);
    });

    testWidgets('a Fade replaces only the caption, never the saved level', (
      tester,
    ) async {
      seed(
        const LooperState(
          tracks: [
            Track(
              state: TrackState.playing,
              lengthFrames: 1000,
              fade: FadeImage(amount: .5, target: 0, fullTravelSeconds: 4),
            ),
            Track(
              channel: 1,
              state: TrackState.playing,
              lengthFrames: 1000,
              fade: FadeImage(amount: 0, target: 0),
            ),
            Track(
              channel: 2,
              state: TrackState.playing,
              lengthFrames: 1000,
              fade: FadeImage(amount: .25, target: .25),
            ),
            Track(channel: 3, state: TrackState.playing, lengthFrames: 1000),
          ],
        ),
      );
      await pump(tester);
      await showMixer(tester);
      String caption(int channel) => tester
          .widget<AppText>(find.byKey(Key('mixer_gain_caption_$channel')))
          .data!;
      expect(caption(0), 'Fading');
      expect(caption(1), 'Faded out');
      expect(caption(2), 'Fade 25%');
      expect(caption(3), isNot(anyOf('Fading', 'Faded out')));
      for (var channel = 0; channel < 4; channel++) {
        expect(
          tester
              .widget<AppText>(find.byKey(Key('mixer_gain_readout_$channel')))
              .data,
          tester
              .widget<AppText>(find.byKey(const Key('mixer_gain_readout_3')))
              .data,
          reason: 'every track keeps its saved unity level',
        );
      }
    });

    testWidgets('the level marker rides the meter, commits once, and a double '
        'tap returns the track to unity', (tester) async {
      seed(
        const LooperState(
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 1000, volume: 0.5),
          ],
        ),
      );
      await pump(tester);
      await showMixer(tester);
      expect(find.byKey(const Key('mixer_level_marker_0')), findsOneWidget);

      final meter = find.byKey(const Key('mixer_level_0'));
      final box = tester.getRect(meter);
      final gesture = await tester.startGesture(box.center);
      await tester.pump();
      await gesture.moveBy(const Offset(0, -20));
      await tester.pump();
      await gesture.moveTo(Offset(box.center.dx, box.top + box.height * 0.1));
      await tester.pump();
      verifyNever(() => bloc.add(any(that: isA<LooperVolumeChanged>())));
      expect(
        tester
            .widget<AppText>(find.byKey(const Key('mixer_gain_readout_0')))
            .data,
        '−0.6 dB',
      );

      await gesture.up();
      await tester.pump();
      final levels = verify(
        () => bloc.add(captureAny(that: isA<LooperVolumeChanged>())),
      ).captured.cast<LooperVolumeChanged>();
      expect(levels, hasLength(1));
      // The marker travels in decibels; 10% from the top is near unity.
      expect(levels.single.volume, closeTo(0.94, 0.05));

      await tester.tap(meter);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(meter);
      await tester.pumpAndSettle();
      final unity = verify(
        () => bloc.add(captureAny(that: isA<LooperVolumeChanged>())),
      ).captured.cast<LooperVolumeChanged>();
      expect(unity.last.volume, 1);
    });

    for (final gain in [0.0, 1.0, 2.0]) {
      testWidgets('gain $gain keeps its logarithmic marker body inside the '
          'meter', (tester) async {
        seed(LooperState(tracks: [Track(volume: gain)]));
        await pump(tester);
        await showMixer(tester);

        final meter = tester.getRect(find.byKey(const Key('mixer_level_0')));
        final marker = tester.getRect(
          find.byKey(const Key('mixer_level_marker_0')),
        );
        final unity = tester.getRect(find.byKey(const Key('mixer_unity_0')));
        expect(marker.top, greaterThanOrEqualTo(meter.top));
        expect(marker.bottom, lessThanOrEqualTo(meter.bottom));
        final expected = gain == 0
            ? meter.bottom - marker.height
            : gain == 2
            ? meter.top
            : unity.top;
        expect(marker.top, closeTo(expected, 0.02));
        expect(
          tester
              .widget<AppText>(find.byKey(const Key('mixer_gain_readout_0')))
              .data,
          switch (gain) {
            0 => '−∞',
            1 => '0.0 dB',
            _ => '+6.0 dB',
          },
        );
      });
    }

    testWidgets('a foreign gain write cancels a live touch draft before lift', (
      tester,
    ) async {
      const original = LooperState(tracks: [Track(volume: 0.5)]);
      final changes = StreamController<LooperState>.broadcast();
      addTearDown(changes.close);
      seed(original);
      whenListen(bloc, changes.stream, initialState: original);
      await pump(tester);
      await showMixer(tester);

      final meter = tester.getRect(find.byKey(const Key('mixer_level_0')));
      final gesture = await tester.startGesture(meter.center);
      await gesture.moveBy(const Offset(0, -40));
      await tester.pump();
      changes.add(const LooperState(tracks: [Track(volume: 0.8)]));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<AppText>(find.byKey(const Key('mixer_gain_readout_0')))
            .data,
        '−1.9 dB',
      );
      await gesture.up();
      await tester.pump();
      verifyNever(() => bloc.add(any(that: isA<LooperVolumeChanged>())));
      expect(
        tester
            .widget<AppText>(find.byKey(const Key('mixer_gain_readout_0')))
            .data,
        '−1.9 dB',
      );
    });

    testWidgets('bank changes discard an equal-valued pan draft and metadata '
        'selects through the shared cursor', (tester) async {
      seed(
        LooperState(
          tracks: [
            for (var channel = 0; channel < 8; channel++)
              Track(channel: channel),
          ],
        ),
      );
      await pump(tester);
      await showMixer(tester);

      final pan = tester.getRect(find.byKey(const Key('mixer_pan_0')));
      final gesture = await tester.startGesture(pan.center);
      await gesture.moveBy(const Offset(40, 0));
      await tester.pump();
      control.browseBank(1);
      await tester.pumpAndSettle();
      expect(control.state.activeBank, 1);
      expect(find.byKey(const Key('mixer_pan_0')), findsNothing);
      expect(find.byKey(const Key('mixer_pan_4')), findsOneWidget);
      await gesture.up();
      await tester.pump();
      verifyNever(() => bloc.add(any(that: isA<LooperTrackPanChanged>())));
      await tester.tap(find.byKey(const Key('mixer_select_4')));
      await tester.pump();
      expect(control.state.cursor, 4);
    });

    testWidgets('a held gain tap cannot commit after selecting another track', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track(), Track(channel: 1)]));
      await pump(tester);
      await showMixer(tester);
      final meter = tester.getRect(find.byKey(const Key('mixer_level_0')));
      final oldTouch = await tester.startGesture(meter.center);
      await tester.pump();
      await tester.tap(find.byKey(const Key('mixer_select_1')));
      await tester.pumpAndSettle();
      expect(control.state.cursor, 1);
      await oldTouch.up();
      await tester.pumpAndSettle();
      verifyNever(() => bloc.add(any(that: isA<LooperVolumeChanged>())));
    });

    testWidgets('encoder pan draft cancels on Escape and commits on press', (
      tester,
    ) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);
      await showMixer(tester);
      final bar = find.byKey(const Key('mixer_pan_0'));
      final centre = AppLocalizations.of(tester.element(bar)).routingPanCenter;
      Focus.of(tester.element(bar)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(
        tester
            .widget<AppText>(find.byKey(const Key('mixer_pan_readout_0')))
            .data,
        isNot(centre),
      );
      verifyNever(() => bloc.add(any(that: isA<LooperTrackPanChanged>())));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(
        tester
            .widget<AppText>(find.byKey(const Key('mixer_pan_readout_0')))
            .data,
        centre,
      );
      verifyNever(() => bloc.add(any(that: isA<LooperTrackPanChanged>())));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      final edits = verify(
        () => bloc.add(captureAny(that: isA<LooperTrackPanChanged>())),
      ).captured.cast<LooperTrackPanChanged>();
      expect(edits, hasLength(1));
      expect(edits.single.pan, closeTo(0.05, 0.001));
    });

    testWidgets('the strip meters the two sides separately', (tester) async {
      seed(
        const LooperState(
          tracks: [Track(state: TrackState.playing, lengthFrames: 1000)],
        ),
      );
      setLevels(
        const MeterLevels(tracks: [TrackLevels(peakL: 1, peakR: 0.001)]),
      );
      await pump(tester);
      await showMixer(tester);

      double fill(String key) => tester
          .widget<FractionallySizedBox>(
            find.descendant(
              of: find.byKey(Key(key)),
              matching: find.byType(FractionallySizedBox),
            ),
          )
          .heightFactor!;
      // Left is at full scale, right is all but silent: one lane each, not a
      // single bar of their sum.
      expect(fill('mixer_meter_l_0'), 1);
      expect(fill('mixer_meter_r_0'), lessThan(0.2));
    });

    testWidgets('the reduced-height Mixer keeps its side scale at the meter', (
      tester,
    ) async {
      seed(
        const LooperState(
          tracks: [
            Track(),
            Track(channel: 1),
            Track(channel: 2),
            Track(channel: 3),
          ],
        ),
      );
      await tracks.rename(0, 'GUITAR');
      // Wide enough for the Mixer's top bar, short enough to reduce it.
      await pump(tester, size: const Size(1920, 600));
      await showMixer(tester);
      final scale = tester.getRect(find.byType(StageDbScale).first);
      final meter = tester.getRect(find.byKey(const Key('mixer_level_0')));
      final run = tester.getRect(find.byKey(const Key('stage_mixer_run')));
      final factor = scale.height / MixerColumn.minimumHeight;
      expect(factor, lessThan(1));
      expect(
        run.width,
        closeTo(
          tester.getSize(find.byType(TracksView)).width -
              2 * StageTopBar.sideInset -
              2 * StageDbScale.width * factor -
              32 * factor,
          0.05,
        ),
      );
      final title = tester.renderObject<RenderParagraph>(find.text('GUITAR'));
      expect(title.size.height, lessThan(50));
      expect(
        tester.getSize(find.byKey(const Key('mixer_mute_0'))).width,
        greaterThan(35),
      );
      final sizes = <double>{};
      for (final key in ['mixer_mute_0', 'mixer_solo_0', 'mixer_fx_edit_0']) {
        final text = find.descendant(
          of: find.byKey(Key(key)),
          matching: find.byType(Text),
        );
        final label = tester.renderObject<RenderParagraph>(text);
        expect(label.size.height, lessThan(35));
        // Every label fits on one line inside its button, at one shared
        // size: a narrow strip shrinks the row together.
        expect(label.didExceedMaxLines, isFalse, reason: key);
        expect(
          label.size.width,
          lessThanOrEqualTo(tester.getSize(find.byKey(Key(key))).width),
          reason: key,
        );
        sizes.add(tester.widget<Text>(text).style!.fontSize!);
      }
      expect(sizes, hasLength(1));
      expect(
        meter.top,
        closeTo(scale.top + MixerColumn.meterTopInset * factor, 0.05),
      );
      expect(
        meter.bottom,
        closeTo(scale.bottom - MixerColumn.meterBottomInset * factor, 0.05),
      );
      final marks = [0, -6, -12, -18, -24, -36, -48, -60];
      for (var index = 0; index < marks.length - 1; index++) {
        final upper = tester.getRect(
          find.descendant(
            of: find.byType(StageDbScale).first,
            matching: find.text('${marks[index]}'),
          ),
        );
        final lower = tester.getRect(
          find.descendant(
            of: find.byType(StageDbScale).first,
            matching: find.text('${marks[index + 1]}'),
          ),
        );
        expect(upper.bottom, lessThanOrEqualTo(lower.top));
      }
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

    testWidgets('Wave fits the desktop launch size with four tracks', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(800, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      seed(
        LooperState(
          tracks: [
            for (var i = 0; i < 4; i++)
              Track(channel: i, state: TrackState.playing, lengthFrames: 96000),
          ],
        ),
      );
      tracks.showView(StageView.wave);
      await pump(tester);
      expect(tester.takeException(), isNull);
      for (var channel = 0; channel < 4; channel++) {
        final row = find.byKey(Key('wave_row_$channel'));
        expect(row, findsOneWidget);
        expect(find.byKey(Key('wave_name_$channel')), findsOneWidget);
        await tester.tap(row);
        await tester.pump();
        expect(control.state.cursor, channel);
        verifyNever(() => bloc.add(LooperRecordPressed(channel)));
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets(
      'bars describe divided and multiple takes on both stage views',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1920, 1080));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        seed(
          const LooperState(
            status: EngineStatus(sampleRate: 48000),
            transport: TransportState(
              masterLengthFrames: 384000,
              loopBars: 4,
              looperMode: LooperMode.sync,
            ),
            tracks: [
              Track(state: TrackState.playing, lengthFrames: 96000),
              Track(channel: 1),
              Track(
                channel: 2,
                state: TrackState.playing,
                lengthFrames: 768000,
                multiple: 2,
              ),
            ],
          ),
        );
        await pump(tester);
        for (final count in [
          (channel: 0, bars: '1'),
          (channel: 2, bars: '8'),
        ]) {
          expect(
            find.descendant(
              of: find.byKey(Key('tracks_bars_${count.channel}')),
              matching: find.text(count.bars),
            ),
            findsOneWidget,
          );
        }
        expect(
          find.descendant(
            of: find.byKey(const Key('tracks_bars_1')),
            matching: find.text('—'),
          ),
          findsOneWidget,
        ); // the empty track

        tracks.showView(StageView.wave);
        await tester.pump();
        expect(
          tester
              .widgetList<WaveformView>(find.byType(WaveformView))
              .map((waveform) => waveform.bars),
          [1, 0, 8],
        );
      },
    );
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

      testWidgets('band readouts changing move nothing in the band ($at)', (
        tester,
      ) async {
        const keys = [
          'stage_band_bpm',
          'stage_band_mode',
          'stage_menu_button',
          'stage_lock',
        ];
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
        for (final (looper, timing) in variants) {
          seed(looper);
          recordTiming = _recordTiming(timing);
          await remount(tester, size);
          expect(tester.takeException(), isNull);
          final rects = [for (final key in keys) rectOf(tester, key)];
          first ??= rects;
          expect(rects, first);
        }
      });

      testWidgets('track meta counts changing move nothing in the row ($at)', (
        tester,
      ) async {
        LooperState rig({
          required int lengthFrames,
          required int peelDepth,
          required bool reversed,
        }) => LooperState(
          status: const EngineStatus(sampleRate: 48000),
          transport: const TransportState(
            masterLengthFrames: 1000,
            loopBars: 1,
          ),
          tracks: [
            Track(
              state: TrackState.playing,
              lengthFrames: lengthFrames,
              peelDepth: peelDepth,
              reversed: reversed,
            ),
            const Track(
              channel: 1,
              state: TrackState.playing,
              lengthFrames: 1000,
            ),
          ],
        );
        List<Rect>? first;
        for (final looper in [
          rig(lengthFrames: 1000, peelDepth: 0, reversed: false),
          rig(lengthFrames: 128000, peelDepth: 11, reversed: true),
          rig(lengthFrames: 16000, peelDepth: 3, reversed: false),
        ]) {
          seed(looper);
          await remount(tester, size);
          expect(tester.takeException(), isNull);
          final rects = [
            for (final channel in [0, 1])
              ...slotRects(find.byKey(Key('tracks_meta_$channel'))),
          ];
          expect(rects, hasLength(8));
          first ??= rects;
          expect(rects, first);
        }
      });

      testWidgets('Wave meta counts changing move nothing in the row ($at)', (
        tester,
      ) async {
        tracks.showView(StageView.wave);
        List<Rect>? first;
        for (final lengthFrames in const [1000, 128000]) {
          seed(
            LooperState(
              status: const EngineStatus(sampleRate: 48000),
              transport: const TransportState(
                masterLengthFrames: 1000,
                loopBars: 1,
              ),
              tracks: [
                Track(state: TrackState.playing, lengthFrames: lengthFrames),
              ],
            ),
          );
          await remount(tester, size);
          expect(tester.takeException(), isNull);
          final rects = slotRects(find.byKey(const Key('wave_meta_0')));
          expect(rects, hasLength(3));
          first ??= rects;
          expect(rects, first);
        }
      });

      testWidgets('Mixer readouts changing move nothing in their rows ($at)', (
        tester,
      ) async {
        tracks.showView(StageView.mixer);
        List<Rect>? first;
        for (final (volume, pan, lengthFrames) in const [
          (1.0, 0.0, 1000),
          (0.0, -1.0, 128000),
          (0.001, 0.05, 16000),
          (2.0, 1.0, 1000),
        ]) {
          seed(
            LooperState(
              status: const EngineStatus(sampleRate: 48000),
              transport: const TransportState(
                masterLengthFrames: 1000,
                loopBars: 1,
              ),
              tracks: [
                Track(
                  state: TrackState.playing,
                  lengthFrames: lengthFrames,
                  volume: volume,
                  pan: pan,
                ),
              ],
            ),
          );
          await remount(tester, size);
          expect(tester.takeException(), isNull);
          final rects = [
            for (final row in const [
              'mixer_meta_0',
              'mixer_pan_row_0',
              'mixer_gain_row_0',
            ])
              ...slotRects(find.byKey(Key(row))),
          ];
          expect(rects, hasLength(7));
          first ??= rects;
          expect(rects, first);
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

        expect(find.byType(ConsoleDialogShell), findsNothing);
      },
    );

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

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.byType(ConsoleDialogShell), findsNothing);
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
          for (var frame = 0; frame < 20; frame++) {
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
        'still shows on the centre, over them, and the backing name gives '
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
      // The backing name gave way first: cut short to nothing much.
      final name = tester.getSize(
        find.text('A very long backing track name for the whole set'),
      );
      expect(name.width, lessThan(StageBackingPill.nameWidth / 2));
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
        for (var frame = 0; frame < 20; frame++) {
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

      expect(find.byType(ConsoleDialogShell), findsNothing);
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
      expect(find.byType(ConsoleDialogShell), findsNothing);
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
        await control.clearAll();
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
        await control.clearAll();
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

    testWidgets('an empty-rig clear-all shows no toast', (tester) async {
      seed(const LooperState(tracks: [Track()]));
      await pump(tester);

      // Nothing to restore, so clearAll never fires the cue — no toast, no
      // lingering timer.
      await control.clearAll();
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
}

/// Records every route pushed onto the navigator it observes.
class _PushObserver extends NavigatorObserver {
  new(this.onPush);

  final void Function(Route<dynamic> route) onPush;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      onPush(route);
}
