@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/pedal_setup/expression_position_panel.dart';
import 'package:segno/control/view/pedal_setup/external_control_target_list.dart';
import 'package:segno/control/view/pedal_setup/external_pedal_art.dart';
import 'package:segno/control/view/pedal_setup/pedal_setup_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/cubit/fade_durations_cubit.dart';
import 'package:segno/looper/cubit/playback_options_cubit.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/cubit/record_timing_cubit.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/click_mode.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/model/one_shot.dart';
import 'package:segno/looper/model/overdub_decay.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/mock_click_tempo_settings.dart';
import '../helpers/mock_decay_playback_settings.dart';
import '../helpers/test_log.dart';
import '../instruments/helpers/instruments_rig.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

/// The CTRL jacks on the Pedals page, drawn at the console's own size.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    // The control rows draw catalogue pedals.
    await loadFxStompArt();
  });

  late _MockLooperRepository looper;
  late StreamController<LooperState> looperStates;
  late SettingsRepository settings;
  late RecordSettings record;
  late RecordTimingCubit timing;
  late RecordTiming confirmedTiming;
  late GridDivision rememberedDivision;

  setUp(() {
    looper = _MockLooperRepository();
    registerFallbackValue(<FxControlReach>[]);
    when(() => looper.fxReachFits(any())).thenReturn(true);
    confirmedTiming = RecordTiming.immediately;
    rememberedDivision = GridDivision.off;
    when(() => looper.sessionRevision).thenReturn(0);
    when(() => looper.mixGeneration).thenReturn(0);
    when(() => looper.laneCount(any())).thenReturn(1);
    when(() => looper.inputSetup).thenReturn(const InputSetup.empty());
    when(() => looper.mixSettingsSnapshot).thenReturn(MixSettingsSnapshot());
    looperStates = StreamController<LooperState>.broadcast();
    when(() => looper.looperState).thenAnswer((_) => looperStates.stream);
    when(() => looper.monitorChanges).thenAnswer((_) => const Stream.empty());
    when(() => looper.monitorParamChanges)
        .thenAnswer((_) => const Stream.empty());
    when(() => looper.rigReplaced).thenAnswer((_) => const Stream.empty());
    when(() => looper.masterGain).thenReturn(1);
    when(() => looper.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => looper.state).thenReturn(
      LooperState(
        tracks: [for (var i = 0; i < 8; i++) Track(channel: i)],
        status: const EngineStatus(sampleRate: 48000),
      ),
    );
    when(() => looper.trackEffects(any())).thenReturn(const []);
    when(() => looper.monitorEffects(any())).thenReturn(const []);
    when(() => looper.laneEffects(any(), any())).thenReturn(const []);
    when(() => looper.outputEffects(any())).thenReturn(const []);
    when(() => looper.allTracksEffects).thenReturn(const []);
    when(() => looper.allMonitors()).thenReturn(const {});
    when(() => looper.allLaneChains()).thenReturn(const {});
    // One recorded track carries two effects, so the pickers have a chain
    // to offer and a parameter list to show.
    when(() => looper.allTrackChains())
        .thenReturn(const {0: FxChainEnvelope()});
    // One factory rack, so the rows draw the pictures the Effects page does:
    // each pedal's own, and the rack's for the chain as a whole.
    const rack = FxRack(id: 'rack-1', name: 'Clean Rhythm', art: 'guitar');
    when(() => looper.trackEffects(0)).thenReturn([
      BuiltInEffect(
        type: TrackEffectType.drive,
        slotId: 'drive-1',
        rack: rack,
        module: 'Overdrive',
      ),
      BuiltInEffect(
        type: TrackEffectType.reverb,
        slotId: 'reverb-1',
        rack: rack,
        module: 'Reverb',
      ),
    ]);
    when(() => looper.trackChainEnabled(any())).thenReturn(true);
    when(() => looper.setMasterGain(any())).thenReturn(EngineResult.ok);
    when(() => looper.lengthSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => looper.recordLengthCaptureLocked).thenReturn(false);
    when(() => looper.recordTimingFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => looper.recordTimingCaptureLocked).thenReturn(false);
    when(() => looper.recordTimingSettingsSettled).thenReturn(true);
    when(() => looper.recordTimingRecoveryRequired).thenReturn(false);
    when(() => looper.defaultRecordTiming).thenAnswer((_) => confirmedTiming);
    when(() => looper.trackRecordTimingOverrides).thenReturn(const {});
    when(() => looper.recordTimingRestartIntent).thenAnswer(
      (_) => (
        defaultTiming: confirmedTiming,
        rememberedDivision: rememberedDivision,
        trackOverrides: const <int, RecordTiming>{},
      ),
    );
    when(() => looper.settleRecordTimingSettings())
        .thenAnswer((_) async => EngineResult.ok);
    when(
      () => looper.setRecordTimingSettings(
        defaultTiming: any(named: 'defaultTiming'),
        rememberedDivision: any(named: 'rememberedDivision'),
        trackOverrides: any(named: 'trackOverrides'),
        released: any(named: 'released'),
        editMask: any(named: 'editMask'),
      ),
    ).thenAnswer((call) {
      confirmedTiming = call.namedArguments[#defaultTiming] as RecordTiming;
      rememberedDivision =
          call.namedArguments[#rememberedDivision] as GridDivision;
      return EngineResult.ok;
    });
    when(() => looper.lengthSettingsSettled).thenReturn(true);
    when(() => looper.lengthRecoveryRequired).thenReturn(false);
    when(() => looper.trackLengthPresetOverrides).thenReturn(const {});
    when(() => looper.sessionTransport).thenAnswer(
      (_) => TransportState(
        recordTiming: confirmedTiming,
        quantizeDiv: rememberedDivision,
      ),
    );
    when(() => looper.settleLengthSettings())
        .thenAnswer((_) async => EngineResult.ok);
    when(
      () => looper.setLengthSettings(
        defaultBars: any(named: 'defaultBars'),
        overrides: any(named: 'overrides'),
        released: any(named: 'released'),
        mode: any(named: 'mode'),
      ),
    ).thenReturn(EngineResult.ok);
    when(() => looper.setRecDub(enabled: any(named: 'enabled')))
        .thenReturn(EngineResult.ok);
    when(
      () => looper.setTrackEffectParam(
        channel: any(named: 'channel'),
        index: any(named: 'index'),
        param: any(named: 'param'),
        value: any(named: 'value'),
      ),
    ).thenReturn(EngineResult.ok);
    when(() => looper.setVolume(any(), channel: any(named: 'channel')))
        .thenReturn(EngineResult.ok);
  });

  setUpAll(() {
    registerFallbackValue(LooperMode.multi);
    registerFallbackValue(RecordTiming.immediately);
    registerFallbackValue(GridDivision.off);
    registerFallbackValue(<int, RecordTiming>{});
  });

  tearDown(() async {
    await looperStates.close();
  });

  late FakePedalLink transport;
  late PedalRepository pedal;

  void screenshotTestWidgets(
    String description,
    WidgetTesterCallback callback, {
    bool skip = false,
  }) => testWidgets(description, (tester) async {
    try {
      await callback(tester);
    } finally {
      // End the live hello watchdog before Flutter checks for leaked timers.
      unawaited(pedal.dispose());
    }
  }, skip: skip);

  Future<void> pump(
    WidgetTester tester, {
    ExternalJackSetup? jack,
    ExternalJackSetup? ctrl2,
    Locale? locale,
    OneShotSnapshot? oneShotSnapshot,
    ClickModeSnapshot? clickModeSnapshot,
    RecordStartSnapshot? recordStartSnapshot,
    InstrumentsRig? instruments,
  }) async {
    settings = SettingsRepository(store: FakeKeyValueStore());
    await settings.restoreRecordTimingCheckpoint((
      quantize: false,
      division: GridDivision.off.code,
      trackOverrides: {},
    ));
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: FakeAudioEngine(),
      exportsRoot: () async => '.',
    );
    addTearDown(performance.dispose);
    transport = FakePedalLink();
    pedal = PedalRepository(transport);
    addTearDown(() => unawaited(pedal.dispose()));
    final pedalCubit = PedalCubit(pedal: pedal);
    addTearDown(() => unawaited(pedalCubit.close()));
    final mixSettings = testMixSettings(looper, settings: settings);
    addTearDown(() => unawaited(mixSettings.close()));
    final tempo = MockClickTempoSettings();
    when(() => tempo.recordStartSnapshot).thenReturn(recordStartSnapshot);
    if (recordStartSnapshot != null) {
      when(() => tempo.state).thenReturn(
        tempo.state.copyWith(
          countInBars: recordStartSnapshot.settings.countInBars,
          soundStart: recordStartSnapshot.settings.soundStart,
          recordStartReady: true,
          recordStartInitialized: true,
          recordStartCaptureLocked: recordStartSnapshot.captureLocked,
        ),
      );
    }
    final closeTempo = tempo.close;
    addTearDown(() => unawaited(closeTempo()));
    when(() => tempo.clickModeSnapshot).thenReturn(clickModeSnapshot);
    final decay = MockDecayPlaybackSettings(
      snapshot: DecaySnapshot(defaultPercent: 25, trackOverrides: const {0: 0}),
      oneShot: oneShotSnapshot,
    );
    addTearDown(decay.close);
    record = RecordSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
    );
    addTearDown(() => unawaited(record.close()));
    await record.load();
    final timingOwner = RecordTimingSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
    );
    addTearDown(() => unawaited(timingOwner.close()));
    timing = RecordTimingCubit(settings: timingOwner);
    addTearDown(() => unawaited(timing.close()));
    await timingOwner.load();
    final fade = testFadeSettings();
    addTearDown(() => unawaited(fade.close()));
    final control = ControlCubit(
      sessions: SessionControls(),
      log: silentLog,
      fxPersistence: FxChainPersistence(looper: looper),
      looper: looper,
      mixSettings: mixSettings,
      pedal: pedal,
      settings: settings,
      performance: performance,
      fadeSettings: fade,
      ownedValues: OwnedValuePort(
        looper: looper,
        clickVolume: tempo,
        clickMode: tempo,
        recordStart: tempo,
        decay: decay,
        oneShot: decay,
        recordLength: record,
        recordTiming: timingOwner,
        fade: fade,
        instruments: instruments?.settings,
      ),
      instruments: instruments?.instruments,
      tunerSettings: TunerSettings(settings: settings),
    );
    final tracks = TracksCubit(settings: settings);
    addTearDown(() => unawaited(control.close()));
    addTearDown(() => unawaited(tracks.close()));
    await control.load();
    await control.setPedalSetup(
      control.state.pedalSetup.copyWith(
        external: ExternalPedalSetup()
            .withJack(PedalCtrlJack.ctrl1, jack ?? ExternalJackSetup.empty)
            .withJack(PedalCtrlJack.ctrl2, ctrl2 ?? ExternalJackSetup.empty),
      ),
    );

    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<LooperRepository>.value(value: looper),
          RepositoryProvider<FadeSettings>.value(value: fade),
          // The map's indicators read the frame the app last handed the
          // pedal.
          RepositoryProvider<PedalRepository>.value(value: pedal),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider.value(value: control),
            BlocProvider.value(value: tracks),
            BlocProvider.value(value: pedalCubit),
            BlocProvider<FadeDurationsCubit>(
              create: (_) => FadeDurationsCubit(settings: fade),
            ),
            BlocProvider<TempoCubit>(
              create: (_) => TempoCubit(settings: tempo),
            ),
            BlocProvider<PlaybackOptionsCubit>(
              create: (_) => PlaybackOptionsCubit(settings: decay),
            ),
            BlocProvider<RecordOptionsCubit>(
              create: (_) => RecordOptionsCubit(settings: record),
            ),
            BlocProvider<RecordTimingCubit>.value(value: timing),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: locale,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              fontFamily: SurfaceTheme.displayFont,
              extensions: [
                SurfaceTheme.dark,
                routingGraphThemeFromSurface(SurfaceTheme.dark),
                SpacingTheme.standard,
                NoticeTheme.standard,
              ],
            ),
            home: const PedalSetupPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // The artwork decodes off the test's fake clock, so a golden taken on the
    // pumped frame catches an empty picture. runAsync lets the real decode
    // finish before anything is captured.
    final context = tester.element(find.byType(PedalSetupPage));
    await tester.runAsync(() async {
      for (final art in ExternalPedalArt.artwork.values) {
        await precacheImage(AssetImage(art.asset), context);
      }
      await precacheImage(
        const AssetImage(ExpressionPositionPanel.asset),
        context,
      );
      await precacheImage(
        AssetImage(
          fxFootswitchAsset('guitar'),
          package: FxCatalogueLoader.package,
        ),
        context,
      );
    });
    await tester.pumpAndSettle();
    // The jack the case is about: CTRL 2 when it was given a pedal.
    final open = ctrl2 == null ? 'ctrl1' : 'ctrl2';
    await tester.tap(find.byKey(Key('pedal_setup_jack_$open')));
    await tester.pumpAndSettle();
  }

  Future<void> shot(WidgetTester tester, String name) => expectLater(
    find.byType(MaterialApp),
    matchesGoldenFile('goldens/$name.png'),
  );

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  Future<void> openControl(WidgetTester tester, Object target) =>
      tap(tester, 'external_control_${externalControlKey(target)}');

  Future<void> sweep(
    WidgetTester tester,
    int raw, {
    PedalCtrlJack jack = PedalCtrlJack.ctrl1,
  }) async {
    transport
      ..hello()
      ..emit(
        CtrlMessage(jack: jack, kind: PedalCtrlKind.expression, value: raw),
      );
    await tester.pumpAndSettle();
  }

  /// Closes the switch at [contact] on CTRL 1.
  Future<void> press(
    WidgetTester tester, {
    PedalCtrlContact contact = PedalCtrlContact.tip,
  }) async {
    transport
      ..hello()
      ..emit(
        CtrlMessage(
          jack: PedalCtrlJack.ctrl1,
          contact: contact,
          kind: PedalCtrlKind.switchPedal,
          value: 1,
        ),
      );
    await tester.pumpAndSettle();
  }

  const overdrive = FxSlotTarget(
    address: FxAddress(stage: FxStage.track),
    slotId: 'drive-1',
  );
  const reverb = FxSlotTarget(
    address: FxAddress(stage: FxStage.track),
    slotId: 'reverb-1',
  );
  const level = FxParamTarget(
    address: FxAddress(stage: FxStage.track),
    slotId: 'drive-1',
    param: 1,
  );

  /// Two effects and one parameter.
  final threeControls = ExternalControls(
    activations: const [
      ExternalActivation(target: overdrive),
      ExternalActivation(target: reverb, condition: ExternalCondition.held),
    ],
    parameters: [
      ExternalParameter(
        target: const TrackVolumeTarget(0),
        active: 0.65,
        inactive: 0.2,
      ),
    ],
  );

  /// A single switch that taps the tempo and turns two effects on and off.
  final single = ExternalJackSetup(
    single: ExternalSwitchSetup(
      gestures: const ControlGesturePair(
        press: CommandAction(ControlCommand.tapTempo),
      ),
      controls: ExternalControls(activations: threeControls.activations),
    ),
  );

  /// A dual switch whose second button has both actions and three controls.
  final dual = ExternalJackSetup(
    type: ExternalJackType.dualSwitch,
    dualSecond: ExternalSwitchSetup(
      gestures: const ControlGesturePair(
        press: ModeAction(InteractionMode.mute),
        hold: CommandAction(ControlCommand.clearAll),
      ),
      controls: threeControls,
    ),
  );

  /// A jack taught its whole travel, sweeping a pedal's parameter and one
  /// track's fader.
  final taught = ExternalJackSetup(
    type: ExternalJackType.expression,
    expression: ExternalExpressionSetup(
      calibration: ExpressionCalibration(heel: 0, toe: 255),
      mappings: [
        ExpressionMapping(target: level),
        ExpressionMapping(target: const TrackVolumeTarget(0)),
      ],
    ),
  );

  screenshotTestWidgets('a momentary switch, pressed', (tester) async {
    await pump(tester, jack: single);
    await press(tester);
    await shot(tester, 'pedal_setup_jack_single');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets('a momentary switch, Spanish', (tester) async {
    await pump(tester, jack: single, locale: const Locale('es'));
    await press(tester);
    await shot(tester, 'pedal_setup_jack_single_es');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets('a latching switch, which has one action', (
    tester,
  ) async {
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: single.single.copyWith(
          hardware: ExternalSwitchHardware.latching,
          change: const CommandAction(ControlCommand.tapTempo),
        ),
      ),
    );
    await shot(tester, 'pedal_setup_jack_latching');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets('a dual switch, its second button pressed', (
    tester,
  ) async {
    await pump(tester, jack: dual);
    await tap(tester, 'external_button_1');
    await press(tester, contact: PedalCtrlContact.ring);
    await shot(tester, 'pedal_setup_jack_dual');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets('an expression pedal sweeping two controls', (
    tester,
  ) async {
    await pump(tester, ctrl2: taught);
    await sweep(tester, 80, jack: PedalCtrlJack.ctrl2);
    await shot(tester, 'pedal_setup_jack_expression');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets('an expression pedal that controls nothing yet', (
    tester,
  ) async {
    await pump(
      tester,
      ctrl2: const ExternalJackSetup(type: ExternalJackType.expression),
    );
    await sweep(tester, 80, jack: PedalCtrlJack.ctrl2);
    await shot(tester, 'pedal_setup_jack_expression_empty');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets('an expression pedal with nothing plugged in', (
    tester,
  ) async {
    await pump(tester, ctrl2: taught);
    await shot(tester, 'pedal_setup_jack_not_connected');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets('eleven controls, the ninth place for the rest', (
    tester,
  ) async {
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            activations: const [
              ExternalActivation(
                target: FxChainTarget(FxAddress(stage: FxStage.track)),
              ),
              ExternalActivation(target: overdrive),
              ExternalActivation(
                target: reverb,
                condition: ExternalCondition.held,
              ),
            ],
            parameters: [
              ExternalParameter(target: level, active: 0.8, inactive: 0.2),
              for (var track = 0; track < 7; track++)
                ExternalParameter(
                  target: TrackVolumeTarget(track),
                  active: 0.65,
                  inactive: 0.2,
                ),
            ],
          ),
        ),
      ),
    );
    await shot(tester, 'pedal_setup_controls_more');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets('a control the rig has lost', (tester) async {
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            activations: const [
              ExternalActivation(target: overdrive),
              ExternalActivation(
                target: FxSlotTarget(
                  address: FxAddress(stage: FxStage.track, index: 1),
                  slotId: 'drive-1',
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await shot(tester, 'pedal_setup_control_unavailable');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets("an effect's rule", (tester) async {
    await pump(tester, jack: dual);
    await tap(tester, 'external_button_1');
    await openControl(tester, overdrive);
    await shot(tester, 'pedal_setup_control_dialog_activation');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets("a parameter's two values", (tester) async {
    await pump(tester, jack: dual);
    await tap(tester, 'external_button_1');
    await openControl(tester, const TrackVolumeTarget(0));
    await shot(tester, 'pedal_setup_control_dialog_value');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets("a parameter's range on an expression pedal", (
    tester,
  ) async {
    await pump(tester, ctrl2: taught);
    await sweep(tester, 80, jack: PedalCtrlJack.ctrl2);
    await openControl(tester, level);
    await shot(tester, 'pedal_setup_control_dialog_range');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets('a parameter whose values have names', (tester) async {
    await pump(
      tester,
      recordStartSnapshot: RecordStartSnapshot(
        settings: RecordStartSettings(countInBars: 2, soundStart: false),
        captureLocked: false,
      ),
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            parameters: [
              ExternalParameter(
                target: const CountInValueTarget(),
                condition: ExternalValueCondition.heldReleased,
                active: 2 / 3,
                inactive: 0,
              ),
            ],
          ),
        ),
      ),
    );
    await openControl(tester, const CountInValueTarget());
    await shot(tester, 'pedal_setup_control_dialog_choices');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets('teaching an expression pedal its travel', (
    tester,
  ) async {
    await pump(tester, jack: taught);
    await sweep(tester, 14);
    await tap(tester, 'expression_calibrate');
    await tap(tester, 'expression_capture_heel');
    await sweep(tester, 112);
    await shot(tester, 'external_pedals_expression_calibrate');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets('choosing where a control lives', (tester) async {
    await pump(tester, jack: taught);
    await tap(tester, 'external_add_control');
    await tap(tester, 'expression_kind_recordedTrack');
    await shot(tester, 'external_pedals_expression_destinations');
  }, skip: !rendersScreenshots);

  screenshotTestWidgets('choosing the control itself', (tester) async {
    await pump(tester, jack: taught);
    await tap(tester, 'external_add_control');
    await tap(tester, 'expression_kind_recordedTrack');
    await tap(tester, 'expression_destination_track:0');
    await shot(tester, 'external_pedals_expression_controls');
  }, skip: !rendersScreenshots);

  group("an instrument's controls", () {
    late InstrumentsRig rig;

    setUp(() async {
      rig = InstrumentsRig();
      await rig.start();
      await rig.settings.add(soundId: 'keys', name: 'Electric keys');
      await rig.settings.add(soundId: 'pad', name: 'Warm pad');
      final state = looper.state;
      when(() => looper.state).thenReturn(
        LooperState(
          tracks: state.tracks,
          status: state.status,
          liveSources: [
            for (final i in rig.settings.confirmed.instruments)
              LiveSource.instrument(
                slot: i.slot,
                instrument: i.id,
                name: i.name,
              ),
          ],
        ),
      );
    });
    tearDown(() => rig.dispose());

    screenshotTestWidgets('choosing the instrument', (tester) async {
      await pump(tester, jack: taught, instruments: rig);
      await tap(tester, 'external_add_control');
      await tap(tester, 'expression_kind_instruments');
      await shot(tester, 'external_pedals_expression_instruments');
    }, skip: !rendersScreenshots);

    screenshotTestWidgets('choosing its control', (tester) async {
      final pad = rig.settings.confirmed.instruments.last.id;
      await pump(tester, jack: taught, instruments: rig);
      await tap(tester, 'external_add_control');
      await tap(tester, 'expression_kind_instruments');
      await tap(tester, 'expression_destination_instrument:$pad');
      await shot(tester, 'external_pedals_expression_instrument_controls');
    }, skip: !rendersScreenshots);
  });

  screenshotTestWidgets('choosing a control for a button', (tester) async {
    await pump(tester, jack: dual);
    await tap(tester, 'external_add_control');
    await tap(tester, 'expression_kind_recordedTrack');
    await tap(tester, 'expression_destination_track:0');
    await shot(tester, 'external_pedals_controls_pick');
  }, skip: !rendersScreenshots);

  group('two racks on one chain (#1711)', () {
    const ambience = FxRack(
      id: 'rack-a',
      name: 'Reverb + Delay',
      art: 'guitar',
    );
    const chords = FxRack(id: 'rack-b', name: 'Soft Chords', art: 'guitar');
    setUp(() {
      when(() => looper.trackEffects(0)).thenReturn([
        BuiltInEffect(
          type: TrackEffectType.reverb,
          slotId: 'reverb-1',
          rack: ambience,
          module: 'Reverb',
        ),
        BuiltInEffect(
          type: TrackEffectType.delay,
          slotId: 'delay-1',
          rack: ambience,
          module: 'Delay',
        ),
        BuiltInEffect(
          type: TrackEffectType.drive,
          slotId: 'chords-1',
          rack: chords.copyWith(bypassed: true),
          module: 'Overdrive',
        ),
      ]);
    });

    screenshotTestWidgets('each rack is offered on its own', (tester) async {
      await pump(tester, jack: dual);
      await tap(tester, 'external_add_control');
      await tap(tester, 'expression_kind_recordedTrack');
      await tap(tester, 'expression_destination_track:0');
      await shot(tester, 'external_pedals_controls_pick_racks');
    }, skip: !rendersScreenshots);
  });
}
