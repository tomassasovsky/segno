import 'dart:async';

import 'package:controller_repository/controller_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/mix_value_scale.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/pedal_setup/external_control_target_list.dart';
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
import 'package:segno/looper/model/one_shot.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/double_tap.dart';
import '../helpers/fake_audio_engine.dart';
import '../helpers/mock_click_tempo_settings.dart';
import '../helpers/mock_decay_playback_settings.dart';
import '../helpers/test_fade_settings.dart';
import '../helpers/test_log.dart';
import '../helpers/test_mix_settings.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

/// An expression pedal on a CTRL jack: what the pedal is doing,
/// what it was taught, and what it sweeps.
void main() {
  setUpAll(() => registerFallbackValue(MixSettingsSnapshot()));
  late _MockLooperRepository looper;
  late StreamController<LooperState> looperStates;
  late SettingsRepository settings;
  late ControlCubit control;
  late MockClickTempoSettings tempo;
  late RecordSettings record;
  late RecordTimingCubit timing;
  late TracksCubit tracks;
  late RecordTiming confirmedTiming;
  late GridDivision rememberedDivision;
  late bool timingCapturing;
  late FakePedalLink transport;
  late PedalRepository pedal;
  late MixSettingsSnapshot currentMix;
  MixSettingsSnapshot? pendingMix;

  void expressionTestWidgets(
    String description,
    WidgetTesterCallback callback,
  ) => testWidgets(description, (tester) async {
    try {
      await callback(tester);
    } finally {
      // The hello watchdog is a live timer until the transport is released;
      // close it before Flutter verifies that this test left no timers.
      unawaited(pedal.dispose());
    }
  });

  setUp(() {
    looper = _MockLooperRepository();
    when(() => looper.clickModeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => looper.clickVolumeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => looper.clickModeCaptureLocked).thenReturn(false);
    when(() => looper.clickModeSettled).thenReturn(true);
    // A pedal on an effect setting adds reach, which is weighed (SEG-129).
    when(() => looper.fxReachFits(any())).thenReturn(true);
    looperStates = StreamController<LooperState>.broadcast();
    currentMix = MixSettingsSnapshot(trackLevels: const {0: 1, 1: 1});
    pendingMix = null;
    confirmedTiming = RecordTiming.immediately;
    rememberedDivision = GridDivision.off;
    timingCapturing = false;
    when(() => looper.looperState).thenAnswer((_) => looperStates.stream);
    when(() => looper.monitorChanges).thenAnswer((_) => const Stream.empty());
    when(() => looper.monitorParamChanges)
        .thenAnswer((_) => const Stream.empty());
    when(() => looper.rigReplaced).thenAnswer((_) => const Stream.empty());
    when(() => looper.masterGain).thenReturn(1);
    when(() => looper.state).thenReturn(
      LooperState(
        tracks: [for (var i = 0; i < 2; i++) Track(channel: i)],
        status: const EngineStatus(sampleRate: 48000),
      ),
    );
    when(() => looper.sessionRevision).thenReturn(0);
    when(() => looper.mixGeneration).thenReturn(0);
    when(() => looper.mixSettingsSettled).thenReturn(true);
    when(() => looper.mixRecoveryRequired).thenReturn(false);
    when(() => looper.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => looper.mixSettingsSnapshot).thenAnswer((_) => currentMix);
    when(() => looper.laneCount(any())).thenReturn(1);
    when(() => looper.inputSetup).thenReturn(const InputSetup.empty());
    when(() => looper.validateMixSettings(any())).thenReturn(EngineResult.ok);
    when(() => looper.applyMixSettings(any())).thenAnswer((call) {
      pendingMix = call.positionalArguments.first as MixSettingsSnapshot;
      return EngineResult.ok;
    });
    when(() => looper.settleMixSettings()).thenAnswer((_) async {
      if (pendingMix case final accepted?) currentMix = accepted;
      pendingMix = null;
      return EngineResult.ok;
    });
    when(() => looper.trackEffects(any())).thenReturn(const []);
    when(() => looper.monitorEffects(any())).thenReturn(const []);
    when(() => looper.laneEffects(any(), any())).thenReturn(const []);
    when(() => looper.outputEffects(any())).thenReturn(const []);
    when(() => looper.allTracksEffects).thenReturn(const []);
    when(() => looper.allMonitors()).thenReturn(const {});
    when(() => looper.allLaneChains()).thenReturn(const {});
    when(() => looper.allTrackChains()).thenReturn(const {});
    when(() => looper.trackChainEnabled(any())).thenReturn(true);
    when(() => looper.setMasterGain(any())).thenReturn(EngineResult.ok);
    when(() => looper.lengthSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => looper.recordLengthCaptureLocked).thenReturn(false);
    when(() => looper.recordTimingFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => looper.recordTimingCaptureLocked)
        .thenAnswer((_) => timingCapturing);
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
    when(() => looper.setVolume(any(), channel: any(named: 'channel')))
        .thenReturn(EngineResult.ok);
  });

  setUpAll(() {
    registerFallbackValue(LooperMode.multi);
    registerFallbackValue(RecordTiming.immediately);
    registerFallbackValue(GridDivision.off);
    registerFallbackValue(RecordStartEditKind.countIn);
    registerFallbackValue(<int, RecordTiming>{});
  });

  tearDown(() async {
    await looperStates.close();
  });

  /// Opens the page with [jack] already saved on CTRL 1.
  Future<void> pump(
    WidgetTester tester, {
    ExternalJackSetup? jack,
    double? clickVolume = 1,
    ClickModeSnapshot? clickModeSnapshot,
    RecordStartSnapshot? recordStartSnapshot,
    OneShotSnapshot? oneShotSnapshot,
    RecordTiming currentTiming = RecordTiming.immediately,
    bool captureLocked = false,
  }) async {
    settings = SettingsRepository(store: FakeKeyValueStore());
    confirmedTiming = currentTiming;
    rememberedDivision = currentTiming.division;
    timingCapturing = captureLocked;
    await settings.restoreRecordTimingCheckpoint((
      quantize: currentTiming.quantize,
      division: rememberedDivision.code,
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
    addTearDown(pedal.dispose);
    final mixSettings = testMixSettings(looper, settings: settings);
    addTearDown(() => unawaited(mixSettings.close()));
    final pedalCubit = PedalCubit(pedal: pedal);
    addTearDown(() => unawaited(pedalCubit.close()));
    tempo = MockClickTempoSettings(clickVolume: clickVolume);
    final closeTempo = tempo.close;
    addTearDown(() => unawaited(closeTempo()));
    when(() => tempo.clickModeSnapshot).thenReturn(clickModeSnapshot);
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
    final playback = MockDecayPlaybackSettings(oneShot: oneShotSnapshot);
    addTearDown(playback.close);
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
    final controller = ControllerRepository(
      sources: [ConsoleCtrlSource(pedal)],
    );
    addTearDown(() => unawaited(controller.dispose()));
    final fade = testFadeSettings();
    addTearDown(() => unawaited(fade.close()));
    control = ControlCubit(
      sessions: SessionControls(),
      log: silentLog,
      fxPersistence: FxChainPersistence(looper: looper),
      looper: looper,
      mixSettings: mixSettings,
      controller: controller,
      pedal: pedal,
      settings: settings,
      performance: performance,
      fadeSettings: fade,
      ownedValues: OwnedValuePort(
        looper: looper,
        clickVolume: tempo,
        clickMode: tempo,
        recordStart: tempo,
        decay: playback,
        oneShot: playback,
        recordLength: record,
        recordTiming: timingOwner,
        fade: fade,
      ),
      tunerSettings: TunerSettings(settings: settings),
    );
    tracks = TracksCubit(settings: settings);
    // unawaited: awaiting a cubit close inside a testWidgets body deadlocks
    // on the binding's stream cancellation (flutter/flutter#139870).
    addTearDown(() => unawaited(control.close()));
    addTearDown(() => unawaited(tracks.close()));
    await control.load();
    await control.setPedalSetup(
      control.state.pedalSetup.copyWith(
        external: ExternalPedalSetup().withJack(
          PedalCtrlJack.ctrl1,
          jack ?? const ExternalJackSetup(type: ExternalJackType.expression),
        ),
      ),
    );

    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<LooperRepository>.value(value: looper),
          RepositoryProvider<FadeSettings>.value(value: fade),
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
              create: (_) => PlaybackOptionsCubit(settings: playback),
            ),
            BlocProvider<RecordOptionsCubit>(
              create: (_) => RecordOptionsCubit(settings: record),
            ),
            BlocProvider<RecordTimingCubit>.value(value: timing),
          ],
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              extensions: [
                SurfaceTheme.dark,
                routingGraphThemeFromSurface(SurfaceTheme.dark),
                SpacingTheme.standard,
                NoticeTheme.standard,
              ],
            ),
            home: PedalSetupPage(key: UniqueKey()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pedal_setup_jack_ctrl1')));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)), warnIfMissed: false);
    await tester.pumpAndSettle();
  }

  /// Closes the open control, if there is one: the dialog covers the page.
  Future<void> closeControl(WidgetTester tester) async {
    if (find.byKey(const Key('pedal_control_dialog')).evaluate().isEmpty) {
      return;
    }
    await tester.tap(find.byKey(const Key('pedal_control_done')));
    await tester.pumpAndSettle();
  }

  Future<void> save(WidgetTester tester) async {
    await closeControl(tester);
    await tester.tap(find.byKey(const Key('pedal_setup_save')));
    await tester.pumpAndSettle();
  }

  Future<void> cancel(WidgetTester tester) async {
    await closeControl(tester);
    await tester.tap(find.byKey(const Key('pedal_setup_cancel')));
    await tester.pumpAndSettle();
  }

  /// Opens the control on [target].
  Future<void> openControl(WidgetTester tester, Object target) async {
    await tester.tap(
      find.byKey(Key('external_control_${externalControlKey(target)}')),
    );
    await tester.pumpAndSettle();
  }

  /// The picker's key for one control, which is keyed by its canonical form.
  String targetKey(ControlValueTarget target) =>
      'expression_target_${target.canonicalString()}';

  /// Moves CTRL 1's pedal from legacy test position 0..127 onto UART bytes.
  Future<void> sweep(WidgetTester tester, int raw) async {
    if (pedal.status != PedalLinkStatus.connected) transport.hello();
    transport.emit(
      CtrlMessage(
        jack: PedalCtrlJack.ctrl1,
        kind: PedalCtrlKind.expression,
        value: (raw * 255 / 127).round(),
      ),
    );
    await tester.pumpAndSettle();
  }

  String textOf(String key) =>
      (find.byKey(Key(key)).evaluate().single.widget as dynamic).data as String;

  /// The label a keyed button is showing.
  String labelOf(WidgetTester tester, String key) => tester
      .widgetList<Text>(
        find.descendant(of: find.byKey(Key(key)), matching: find.byType(Text)),
      )
      .map((text) => text.data ?? '')
      .join();

  /// A jack taught its whole travel, sweeping track 1's fader.
  final taught = ExternalJackSetup(
    type: ExternalJackType.expression,
    expression: ExternalExpressionSetup(
      calibration: ExpressionCalibration(heel: 0, toe: 255),
      mappings: [ExpressionMapping(target: const TrackVolumeTarget(0))],
    ),
  );

  group('what the pedal is doing', () {
    expressionTestWidgets('a jack that has reported nothing says so', (
      tester,
    ) async {
      await pump(tester);
      expect(
        textOf('expression_status'),
        'Not connected',
        reason: 'the board reports every jack at link-up, so silence is empty',
      );
      expect(textOf('expression_position'), '—');
      // Nothing to capture: the ends of a travel are readings, and there are
      // none.
      final button = tester.widget<GestureDetector>(
        find.descendant(
          of: find.byKey(const Key('expression_calibrate')),
          matching: find.byType(GestureDetector),
        ),
      );
      expect(button.onTap, isNull);
    });

    expressionTestWidgets(
      'a pedal that has moved but not been taught says so',
      (tester) async {
        await pump(tester);
        await sweep(tester, 64);
        expect(textOf('expression_status'), 'Calibration needed');
        expect(
          textOf('expression_position'),
          '—',
          reason: 'a percentage of an unknown range would mean nothing',
        );
      },
    );

    expressionTestWidgets('a taught pedal reads its position', (tester) async {
      await pump(tester, jack: taught);
      await sweep(tester, 127);
      expect(textOf('expression_position'), '100%');
      await sweep(tester, 0);
      expect(textOf('expression_position'), '0%');
      expect(find.byKey(const Key('expression_status')), findsNothing);
    });
  });

  group('teaching the travel', () {
    Future<void> openCalibrate(WidgetTester tester) async {
      await sweep(tester, 10);
      await tap(tester, 'expression_calibrate');
    }

    expressionTestWidgets('both ends are captured, then staged', (
      tester,
    ) async {
      await pump(tester);
      await openCalibrate(tester);
      await tap(tester, 'expression_capture_heel');
      await sweep(tester, 120);
      await tap(tester, 'expression_capture_toe');
      await tap(tester, 'expression_calibrate_use');

      // Staged into the draft, not saved: Save is what commits it.
      expect(find.byKey(const Key('expression_status')), findsNothing);
      await save(tester);
      final saved = control.state.pedalSetup.external
          .forJack(PedalCtrlJack.ctrl1)
          .expression
          .calibration;
      expect(saved, isNotNull);
      expect(saved!.heel, 20);
      expect(saved.toe, 241);
    });

    expressionTestWidgets('a pedal wired backwards is taken as it is', (
      tester,
    ) async {
      await pump(tester);
      await sweep(tester, 120);
      await tap(tester, 'expression_calibrate');
      await tap(tester, 'expression_capture_heel');
      await sweep(tester, 10);
      await tap(tester, 'expression_capture_toe');
      await tap(tester, 'expression_calibrate_use');
      await save(tester);

      final saved = control.state.pedalSetup.external
          .forJack(PedalCtrlJack.ctrl1)
          .expression
          .calibration!;
      expect(saved.heel, greaterThan(saved.toe));
      // And the readout runs the right way round.
      await sweep(tester, 120);
      expect(textOf('expression_position'), '0%');
    });

    expressionTestWidgets('two ends too close together are refused', (
      tester,
    ) async {
      await pump(tester);
      await openCalibrate(tester);
      await tap(tester, 'expression_capture_heel');
      await sweep(tester, 15);
      await tap(tester, 'expression_capture_toe');
      expect(
        textOf('expression_calibrate_hint'),
        "Move through more of the pedal's travel.",
      );
      final use = tester.widget<GestureDetector>(
        find.descendant(
          of: find.byKey(const Key('expression_calibrate_use')),
          matching: find.byType(GestureDetector),
        ),
      );
      expect(use.onTap, isNull);
    });

    expressionTestWidgets('sweeping to teach the ends writes nothing', (
      tester,
    ) async {
      await pump(tester, jack: taught);
      await openCalibrate(tester);
      // The sweep that opened the view was an ordinary one and did write.
      clearInteractions(looper);
      await sweep(tester, 127);
      verifyNever(() => looper.applyMixSettings(any()));

      // And dispatch comes back when the view closes.
      await tap(tester, 'expression_calibrate_cancel');
      await sweep(tester, 100);
      await sweep(tester, 101);
      verify(() => looper.applyMixSettings(any())).called(1);
    });

    expressionTestWidgets('cancelling leaves the taught travel alone', (
      tester,
    ) async {
      await pump(tester, jack: taught);
      await openCalibrate(tester);
      await tap(tester, 'expression_capture_heel');
      await tap(tester, 'expression_calibrate_cancel');
      await sweep(tester, 127);
      expect(
        textOf('expression_position'),
        '100%',
        reason: 'a half-taught travel must never replace a working one',
      );
    });

    expressionTestWidgets('the cable dropping discards a half-taught travel', (
      tester,
    ) async {
      await pump(tester);
      await openCalibrate(tester);
      await tap(tester, 'expression_capture_heel');
      expect(
        labelOf(tester, 'expression_capture_heel'),
        'Set again',
        reason: 'the first end is captured',
      );

      // The board goes away. Its readings were about hardware that is no
      // longer there.
      transport.emit(
        const CtrlMessage(
          jack: PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.none,
          value: 0,
        ),
      );
      await tester.pumpAndSettle();
      expect(labelOf(tester, 'expression_capture_heel'), 'Set heel');
    });
  });

  group('what it sweeps', () {
    expressionTestWidgets('a control is added through its destination', (
      tester,
    ) async {
      await pump(tester);
      expect(
        textOf('external_controls_empty'),
        'Give this pedal something to control.',
      );

      await tap(tester, 'external_add_control');
      await tap(tester, 'expression_kind_recordedTrack');
      await tap(tester, 'expression_destination_track:1');
      await tap(tester, targetKey(const TrackVolumeTarget(1)));
      await save(tester);

      expect(
        control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single
            .target,
        const TrackVolumeTarget(1),
      );
    });

    expressionTestWidgets(
      'Click appears under Outputs and keeps the normal full range on Save',
      (tester) async {
        await pump(tester);
        await tap(tester, 'external_add_control');
        await tap(tester, 'expression_kind_output');
        await tap(tester, 'expression_destination_click');
        await tap(tester, targetKey(const ClickVolumeTarget()));
        await openControl(tester, const ClickVolumeTarget());
        expect(textOf('expression_endpoint_heel_label'), '0%');
        expect(textOf('expression_endpoint_toe_label'), '200%');
        await save(tester);
        final mapping = control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single;
        expect(mapping.target, const ClickVolumeTarget());
        expect((mapping.heel, mapping.toe), (0, 1));
        verifyNever(() => looper.setClickVolume(any()));
      },
    );

    expressionTestWidgets(
      'Loop/Once keeps full range, Escape, Save and Cancel in the draft',
      (tester) async {
        await pump(
          tester,
          oneShotSnapshot: OneShotSnapshot(
            defaultOneShot: false,
            trackOverrides: const {},
          ),
        );
        await tap(tester, 'external_add_control');
        await tap(tester, 'expression_kind_loopControls');
        await tap(tester, 'expression_destination_loop:defaults');
        await tap(tester, targetKey(const DefaultOneShotTarget()));
        await openControl(tester, const DefaultOneShotTarget());
        expect(textOf('expression_endpoint_heel_label'), 'Loop');
        expect(textOf('expression_endpoint_toe_label'), 'Once');
        await tap(tester, 'expression_endpoint_heel_once');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(textOf('expression_endpoint_heel_label'), 'Loop');
        await tap(tester, 'expression_endpoint_heel_once');
        await save(tester);
        final saved = control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single;
        expect(saved.target, const DefaultOneShotTarget());
        expect((saved.heel, saved.toe), (1, 1));
        await openControl(tester, const DefaultOneShotTarget());
        await tap(tester, 'expression_endpoint_heel_loop');
        await cancel(tester);
        final afterCancel = control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single;
        expect((afterCancel.heel, afterCancel.toe), (1, 1));
        verifyNever(
          () => looper.setOneShotSnapshot(
            defaultOneShot: any(named: 'defaultOneShot'),
            trackOverrides: any(named: 'trackOverrides'),
            released: any(named: 'released'),
          ),
        );
      },
    );

    expressionTestWidgets(
      'Record length saves Auto to 64 bars without touching playback',
      (tester) async {
        await pump(tester);
        clearInteractions(looper);
        await tap(tester, 'external_add_control');
        await tap(tester, 'expression_kind_loopControls');
        await tap(tester, 'expression_destination_loop:defaults');
        await tap(tester, targetKey(const DefaultRecordLengthTarget()));
        await openControl(tester, const DefaultRecordLengthTarget());
        expect(textOf('expression_endpoint_heel_label'), 'Auto');
        expect(textOf('expression_endpoint_toe_label'), '64 bars');
        await save(tester);
        final mapping = control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single;
        expect(mapping.target, const DefaultRecordLengthTarget());
        expect((mapping.heel, mapping.toe), (0, 1));
        verifyNever(
          () => looper.setLengthSettings(
            defaultBars: any(named: 'defaultBars'),
            overrides: any(named: 'overrides'),
            released: any(named: 'released'),
            mode: any(named: 'mode'),
          ),
        );
      },
    );

    expressionTestWidgets(
      'Record timing saves Immediately to sixteenth without changing audio',
      (tester) async {
        await pump(tester);
        expect(timing.state.recordTimingReady, isTrue);
        clearInteractions(looper);
        await tap(tester, 'external_add_control');
        await tap(tester, 'expression_kind_loopControls');
        await tap(tester, 'expression_destination_loop:defaults');
        await tap(tester, targetKey(const DefaultRecordTimingTarget()));
        await openControl(tester, const DefaultRecordTimingTarget());
        expect(textOf('expression_endpoint_heel_label'), 'Immediately');
        expect(textOf('expression_endpoint_toe_label'), '1/16 note');
        await save(tester);
        final mapping = control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single;
        expect(mapping.target, const DefaultRecordTimingTarget());
        expect((mapping.heel, mapping.toe), (0, 1));
        verifyNever(
          () => looper.setRecordTimingSettings(
            defaultTiming: any(named: 'defaultTiming'),
            rememberedDivision: any(named: 'rememberedDivision'),
            trackOverrides: any(named: 'trackOverrides'),
            released: any(named: 'released'),
            editMask: any(named: 'editMask'),
          ),
        );
      },
    );

    expressionTestWidgets(
      'Hear click expression saves Off to Play & record without audio writes',
      (tester) async {
        await pump(
          tester,
          clickModeSnapshot: const ClickModeSnapshot(
            mode: ClickMode.off,
            captureLocked: false,
          ),
        );
        await tap(tester, 'external_add_control');
        await tap(tester, 'expression_kind_loopControls');
        await tap(tester, 'expression_destination_loop:defaults');
        await tap(tester, targetKey(const ClickModeValueTarget()));
        await openControl(tester, const ClickModeValueTarget());
        expect(textOf('expression_endpoint_heel_label'), 'Off');
        expect(textOf('expression_endpoint_toe_label'), 'Play & record');
        await save(tester);
        final mapping = control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single;
        expect(mapping.target, const ClickModeValueTarget());
        expect((mapping.heel, mapping.toe), (0, 1));
        verifyNever(() => tempo.setClickMode(ClickMode.off));
        verifyNever(() => looper.setClickMode(ClickMode.off));
      },
    );

    expressionTestWidgets(
      'Hear click repair Escape and Save retain raw endpoints',
      (tester) async {
        await pump(
          tester,
          clickModeSnapshot: const ClickModeSnapshot(
            mode: ClickMode.recFirst,
            captureLocked: false,
          ),
          jack: ExternalJackSetup(
            type: ExternalJackType.expression,
            expression: ExternalExpressionSetup(
              mappings: [
                ExpressionMapping(
                  target: const TrackVolumeTarget(0),
                  heel: 0.2,
                  toe: 0.8,
                ),
              ],
            ),
          ),
        );
        await openControl(tester, const TrackVolumeTarget(0));
        await tap(tester, 'external_change_control');
        await tap(tester, 'expression_kind_loopControls');
        await tap(tester, 'expression_destination_loop:defaults');
        await tap(tester, targetKey(const ClickModeValueTarget()));
        await openControl(tester, const ClickModeValueTarget());
        await tap(tester, 'expression_endpoint_heel_playRec');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await save(tester);
        final mapping = control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single;
        expect(mapping.target, const ClickModeValueTarget());
        expect((mapping.heel, mapping.toe), (0.2, 0.8));
        verifyNever(() => tempo.setClickMode(ClickMode.playRec));
      },
    );

    expressionTestWidgets(
      'Count-in expression keeps full Off to four-bar range without a write',
      (tester) async {
        await pump(
          tester,
          recordStartSnapshot: RecordStartSnapshot(
            settings: RecordStartSettings(countInBars: 0, soundStart: true),
            captureLocked: false,
          ),
        );
        await tap(tester, 'external_add_control');
        await tap(tester, 'expression_kind_loopControls');
        await tap(tester, 'expression_destination_loop:defaults');
        await tap(tester, targetKey(const CountInValueTarget()));
        await openControl(tester, const CountInValueTarget());
        expect(textOf('expression_endpoint_heel_label'), 'Off');
        expect(textOf('expression_endpoint_toe_label'), '4 bars');
        await save(tester);
        final mapping = control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single;
        expect(mapping.target, const CountInValueTarget());
        expect((mapping.heel, mapping.toe), (0, 1));
        verifyNever(
          () => looper.setRecordStartSettings(
            countInBars: any(named: 'countInBars'),
            soundStart: any(named: 'soundStart'),
            editKind: any(named: 'editKind'),
            releasedSettings: any(named: 'releasedSettings'),
          ),
        );
      },
    );

    expressionTestWidgets(
      'Count-in repair Escape keeps exact authored raw endpoints',
      (tester) async {
        await pump(
          tester,
          recordStartSnapshot: RecordStartSnapshot(
            settings: RecordStartSettings(countInBars: 1, soundStart: false),
            captureLocked: false,
          ),
          jack: ExternalJackSetup(
            type: ExternalJackType.expression,
            expression: ExternalExpressionSetup(
              mappings: [
                ExpressionMapping(
                  target: const TrackVolumeTarget(0),
                  heel: 0.2,
                  toe: 0.8,
                ),
              ],
            ),
          ),
        );
        await openControl(tester, const TrackVolumeTarget(0));
        await tap(tester, 'external_change_control');
        await tap(tester, 'expression_kind_loopControls');
        await tap(tester, 'expression_destination_loop:defaults');
        await tap(tester, targetKey(const CountInValueTarget()));
        await openControl(tester, const CountInValueTarget());
        await tap(tester, 'expression_endpoint_heel_4');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await save(tester);
        final mapping = control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single;
        expect(mapping.target, const CountInValueTarget());
        expect((mapping.heel, mapping.toe), (0.2, 0.8));
      },
    );

    expressionTestWidgets('Multi offers independent track timing', (
      tester,
    ) async {
      const target = TrackRecordTimingTarget(0);
      await pump(tester);
      await tap(tester, 'external_add_control');
      await tap(tester, 'expression_kind_recordedTrack');
      await tap(tester, 'expression_destination_track:0');
      await tap(tester, targetKey(target));
      await openControl(tester, target);
      expect(
        tester
            .widget<LoopSlider>(
              find.byKey(const Key('expression_endpoint_heel')),
            )
            .enabled,
        isTrue,
      );
      await save(tester);
      expect(
        control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single
            .target,
        target,
      );
    });

    expressionTestWidgets(
      'capture keeps a saved timing row visible but disables its edit',
      (tester) async {
        const target = TrackRecordTimingTarget(0);
        await pump(
          tester,
          captureLocked: true,
          jack: ExternalJackSetup(
            type: ExternalJackType.expression,
            expression: ExternalExpressionSetup(
              mappings: [
                ExpressionMapping(target: target, heel: 0.2, toe: 0.8),
              ],
            ),
          ),
        );
        expect(timing.state.recordTimingReady, isTrue);
        await openControl(tester, target);
        expect(
          textOf('pedal_control_label'),
          'Finish recording to change record timing.',
        );
        expect(
          tester
              .widget<LoopSlider>(
                find.byKey(const Key('expression_endpoint_heel')),
              )
              .enabled,
          isFalse,
        );
        final saved = control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single;
        expect(saved.target, target);
        expect((saved.heel, saved.toe), (0.2, 0.8));
      },
    );

    expressionTestWidgets(
      'Multi retains a saved Track length row with a clear lock reason',
      (tester) async {
        const target = TrackRecordLengthTarget(0);
        await pump(
          tester,
          jack: ExternalJackSetup(
            type: ExternalJackType.expression,
            expression: ExternalExpressionSetup(
              mappings: [
                ExpressionMapping(target: target, heel: 0.2, toe: 0.8),
              ],
            ),
          ),
        );
        await openControl(tester, target);
        expect(
          textOf('pedal_control_label'),
          'Track length follows Loop defaults in Multi.',
        );
        expect(
          tester
              .widget<LoopSlider>(
                find.byKey(const Key('expression_endpoint_heel')),
              )
              .enabled,
          isFalse,
        );
        final saved = control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single;
        expect(saved.target, target);
        expect((saved.heel, saved.toe), (0.2, 0.8));
      },
    );

    expressionTestWidgets('a double tap puts each endpoint back to the travel '
        'a new control has', (tester) async {
      const target = TrackVolumeTarget(0);
      await pump(
        tester,
        jack: ExternalJackSetup(
          type: ExternalJackType.expression,
          expression: ExternalExpressionSetup(
            calibration: ExpressionCalibration(heel: 0, toe: 255),
            mappings: [ExpressionMapping(target: target, heel: 0.5, toe: 0.6)],
          ),
        ),
      );
      await openControl(tester, target);
      for (final id in ['heel', 'toe']) {
        await doubleTap(tester, find.byKey(Key('expression_endpoint_$id')));
      }
      await save(tester);
      final saved = control.state.pedalSetup.external
          .forJack(PedalCtrlJack.ctrl1)
          .expression
          .mappings
          .single;
      expect((saved.heel, saved.toe), (0, target.mappingTop));
    });

    expressionTestWidgets('an endpoint moves, and the pedal writes it', (
      tester,
    ) async {
      await pump(tester, jack: taught);
      await openControl(tester, const TrackVolumeTarget(0));
      // Drag the heel slider to its middle.
      final slider = find.byKey(const Key('expression_endpoint_heel'));
      await tester.tapAt(tester.getCenter(slider));
      // A single tap lands once no second one came.
      await tester.pump(const Duration(milliseconds: 400));
      expect(textOf('expression_endpoint_heel_label'), '−27.0 dB');

      await save(tester);
      await sweep(tester, 0);
      await sweep(tester, 1);
      final written =
          (verify(() => looper.applyMixSettings(captureAny())).captured.last
                  as MixSettingsSnapshot)
              .trackLevels[0]!;
      expect(written, closeTo(mixerGainAt(0.5), 0.002));
    });

    expressionTestWidgets(
      'level faders cap both endpoints at unity, other targets do not',
      (tester) async {
        final unity = const TrackVolumeTarget(0).mappingTop;
        expect(unity, lessThan(1));
        final cases = <ControlValueTarget, double>{
          const TrackVolumeTarget(0): unity,
          const LaneVolumeTarget(0, 0): unity,
          const MasterGainTarget(): 1,
        };
        for (final MapEntry(key: target, value: max) in cases.entries) {
          await pump(
            tester,
            jack: ExternalJackSetup(
              type: ExternalJackType.expression,
              expression: ExternalExpressionSetup(
                calibration: ExpressionCalibration(heel: 0, toe: 255),
                // A stored toe between unity and full travel plays as before.
                mappings: [
                  ExpressionMapping(target: target, heel: 0.2, toe: 0.95),
                ],
              ),
            ),
          );
          await openControl(tester, target);
          for (final id in ['heel', 'toe']) {
            final slider = find.byKey(Key('expression_endpoint_$id'));
            expect(
              tester.widget<LoopSlider>(slider).max,
              max,
              reason: '$target',
            );
            final rect = tester.getRect(slider);
            // A touch near the right end lands at the max, not past it.
            await tester.tapAt(
              Offset(rect.left + rect.width * 0.97, rect.center.dy),
            );
            await tester.pump(const Duration(milliseconds: 400));
            expect(
              tester.widget<LoopSlider>(slider).value,
              max < 1 ? max : closeTo(0.97, 0.01),
            );
            // Drag well past the right edge: the slider stops at its max.
            await tester.dragFrom(rect.center, const Offset(2000, 0));
            await tester.pumpAndSettle();
            expect(tester.widget<LoopSlider>(slider).value, max);
          }
          await save(tester);
          final saved = control.state.pedalSetup.external
              .forJack(PedalCtrlJack.ctrl1)
              .expression
              .mappings
              .single;
          expect((saved.heel, saved.toe), (max, max), reason: '$target');
        }
      },
    );

    expressionTestWidgets(
      'Escape cancels a heel edit and Enter keeps the next',
      (tester) async {
        await pump(tester, jack: taught);
        await openControl(tester, const TrackVolumeTarget(0));
        final slider = find.byKey(const Key('expression_endpoint_heel'));
        Focus.of(
          tester.element(
            find
                .descendant(of: slider, matching: find.byType(GestureDetector))
                .first,
          ),
        ).requestFocus();
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(tester.widget<LoopSlider>(slider).value, closeTo(0.01, 1e-9));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(tester.widget<LoopSlider>(slider).value, 0);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(tester.widget<LoopSlider>(slider).value, closeTo(0.01, 1e-9));
        await save(tester);
        expect(
          control.state.pedalSetup.external
              .forJack(PedalCtrlJack.ctrl1)
              .expression
              .mappings
              .single
              .heel,
          closeTo(0.01, 1e-9),
        );
      },
    );

    expressionTestWidgets('Escape leaves the saved heel endpoint unchanged', (
      tester,
    ) async {
      await pump(tester, jack: taught);
      await openControl(tester, const TrackVolumeTarget(0));
      final slider = find.byKey(const Key('expression_endpoint_heel'));
      Focus.of(
        tester.element(
          find
              .descendant(of: slider, matching: find.byType(GestureDetector))
              .first,
        ),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(tester.widget<LoopSlider>(slider).value, closeTo(0.01, 1e-9));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(tester.widget<LoopSlider>(slider).value, 0);
      await save(tester);
      expect(
        control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single
            .heel,
        0,
      );
    });

    expressionTestWidgets('a row shows what it is writing right now', (
      tester,
    ) async {
      await pump(tester, jack: taught);
      final key =
          'external_control_value_p'
          '${const TrackVolumeTarget(0).canonicalString()}';
      expect(textOf(key), '—', reason: 'nothing has reported a position');
      await sweep(tester, 127);
      // A level mapping's default toe is unity gain, not the fader's +6 dB.
      expect(textOf(key), '0.0 dB');
    });

    expressionTestWidgets(
      'a control the rig has lost keeps its row and says so',
      (tester) async {
        await pump(
          tester,
          jack: ExternalJackSetup(
            type: ExternalJackType.expression,
            expression: ExternalExpressionSetup(
              calibration: ExpressionCalibration(heel: 0, toe: 255),
              mappings: [
                ExpressionMapping(
                  target: const FxParamTarget(
                    address: FxAddress(stage: FxStage.track),
                    slotId: 'vanished',
                    param: 0,
                  ),
                ),
              ],
            ),
          ),
        );
        await sweep(tester, 127);
        await openControl(
          tester,
          const FxParamTarget(
            address: FxAddress(stage: FxStage.track),
            slotId: 'vanished',
            param: 0,
          ),
        );
        expect(textOf('pedal_control_label'), contains('no longer available'));
        // Shown, never repointed at whatever replaced it.
        expect(find.text('Unavailable'), findsOneWidget);
      },
    );

    expressionTestWidgets('removing a control drops it', (tester) async {
      await pump(tester, jack: taught);
      await openControl(tester, const TrackVolumeTarget(0));
      await tap(tester, 'external_remove_control');
      await save(tester);
      expect(
        control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings,
        isEmpty,
      );
    });

    expressionTestWidgets(
      'changing a control to the one it has moves nothing',
      (tester) async {
        await pump(
          tester,
          jack: ExternalJackSetup(
            type: ExternalJackType.expression,
            expression: ExternalExpressionSetup(
              mappings: [
                ExpressionMapping(target: const TrackVolumeTarget(0)),
                ExpressionMapping(target: const TrackVolumeTarget(1)),
              ],
            ),
          ),
        );
        await openControl(tester, const TrackVolumeTarget(0));
        await tap(tester, 'external_change_control');
        await tap(tester, 'expression_kind_recordedTrack');
        await tap(tester, 'expression_destination_track:0');
        await tap(tester, targetKey(const TrackVolumeTarget(0)));
        await save(tester);

        expect(
          control.state.pedalSetup.external
              .forJack(PedalCtrlJack.ctrl1)
              .expression
              .mappings
              .map((m) => m.target),
          [const TrackVolumeTarget(0), const TrackVolumeTarget(1)],
          reason: 'a choice that changed nothing must not reorder the list',
        );
      },
    );

    expressionTestWidgets('changing a control keeps the endpoints', (
      tester,
    ) async {
      await pump(
        tester,
        jack: ExternalJackSetup(
          type: ExternalJackType.expression,
          expression: ExternalExpressionSetup(
            mappings: [
              ExpressionMapping(
                target: const TrackVolumeTarget(0),
                heel: 0.25,
                toe: 0.75,
              ),
            ],
          ),
        ),
      );
      await openControl(tester, const TrackVolumeTarget(0));
      await tap(tester, 'external_change_control');
      await tap(tester, 'expression_kind_recordedTrack');
      await tap(tester, 'expression_destination_track:1');
      await tap(tester, targetKey(const TrackVolumeTarget(1)));
      await save(tester);

      final mapping = control.state.pedalSetup.external
          .forJack(PedalCtrlJack.ctrl1)
          .expression
          .mappings
          .single;
      expect(mapping.target, const TrackVolumeTarget(1));
      expect(mapping.heel, 0.25);
      expect(mapping.toe, 0.75);
    });

    expressionTestWidgets(
      'Record length repair and Escape preserve authored raw endpoints',
      (tester) async {
        await pump(
          tester,
          jack: ExternalJackSetup(
            type: ExternalJackType.expression,
            expression: ExternalExpressionSetup(
              mappings: [
                ExpressionMapping(
                  target: const TrackVolumeTarget(0),
                  heel: 0.2,
                  toe: 0.8,
                ),
              ],
            ),
          ),
        );
        clearInteractions(looper);
        await openControl(tester, const TrackVolumeTarget(0));
        await tap(tester, 'external_change_control');
        await tap(tester, 'expression_kind_loopControls');
        await tap(tester, 'expression_destination_loop:defaults');
        await tap(tester, targetKey(const DefaultRecordLengthTarget()));
        await openControl(tester, const DefaultRecordLengthTarget());
        final slider = find.byKey(const Key('expression_endpoint_heel'));
        Focus.of(
          tester.element(
            find
                .descendant(of: slider, matching: find.byType(GestureDetector))
                .first,
          ),
        ).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await save(tester);
        final mapping = control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single;
        expect(mapping.target, const DefaultRecordLengthTarget());
        expect((mapping.heel, mapping.toe), (0.2, 0.8));
        verifyNever(
          () => looper.setLengthSettings(
            defaultBars: any(named: 'defaultBars'),
            overrides: any(named: 'overrides'),
            released: any(named: 'released'),
            mode: any(named: 'mode'),
          ),
        );
      },
    );

    expressionTestWidgets(
      'Record timing repair and Escape keep exact authored endpoints',
      (tester) async {
        await pump(
          tester,
          jack: ExternalJackSetup(
            type: ExternalJackType.expression,
            expression: ExternalExpressionSetup(
              mappings: [
                ExpressionMapping(
                  target: const TrackVolumeTarget(0),
                  heel: 0.2,
                  toe: 0.8,
                ),
              ],
            ),
          ),
        );
        clearInteractions(looper);
        await openControl(tester, const TrackVolumeTarget(0));
        await tap(tester, 'external_change_control');
        await tap(tester, 'expression_kind_loopControls');
        await tap(tester, 'expression_destination_loop:defaults');
        await tap(tester, targetKey(const DefaultRecordTimingTarget()));
        await openControl(tester, const DefaultRecordTimingTarget());
        final slider = find.byKey(const Key('expression_endpoint_heel'));
        Focus.of(
          tester.element(
            find
                .descendant(of: slider, matching: find.byType(GestureDetector))
                .first,
          ),
        ).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await save(tester);
        final mapping = control.state.pedalSetup.external
            .forJack(PedalCtrlJack.ctrl1)
            .expression
            .mappings
            .single;
        expect(mapping.target, const DefaultRecordTimingTarget());
        expect((mapping.heel, mapping.toe), (0.2, 0.8));
        verifyNever(
          () => looper.setRecordTimingSettings(
            defaultTiming: any(named: 'defaultTiming'),
            rememberedDivision: any(named: 'rememberedDivision'),
            trackOverrides: any(named: 'trackOverrides'),
            released: any(named: 'released'),
            editMask: any(named: 'editMask'),
          ),
        );
      },
    );

    expressionTestWidgets('a level reads in dB, to a screen reader too', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      const target = TrackVolumeTarget(0);
      await pump(
        tester,
        jack: ExternalJackSetup(
          type: ExternalJackType.expression,
          expression: ExternalExpressionSetup(
            mappings: [ExpressionMapping(target: target, heel: 0.5)],
          ),
        ),
      );
      await openControl(tester, target);
      expect(textOf('expression_endpoint_heel_label'), '−27.0 dB');
      // A new level mapping tops out at unity, not the fader's +6 dB.
      expect(textOf('expression_endpoint_toe_label'), '0.0 dB');

      final slider = find.byKey(const Key('expression_endpoint_heel'));
      expect(tester.getSemantics(slider).value, '−27.0 dB');
      Focus.of(
        tester.element(
          find
              .descendant(of: slider, matching: find.byType(GestureDetector))
              .first,
        ),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(tester.getSemantics(slider).value, '−26.3 dB');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(tester.getSemantics(slider).value, '−27.0 dB');
      semantics.dispose();
    });

    expressionTestWidgets('Click reads in percent of unity', (tester) async {
      final semantics = tester.ensureSemantics();
      const target = ClickVolumeTarget();
      await pump(
        tester,
        jack: ExternalJackSetup(
          type: ExternalJackType.expression,
          expression: ExternalExpressionSetup(
            mappings: [ExpressionMapping(target: target, heel: 0.5)],
          ),
        ),
      );
      await openControl(tester, target);
      expect(
        tester
            .getSemantics(find.byKey(const Key('expression_endpoint_heel')))
            .value,
        '100%',
      );
      expect(
        tester
            .getSemantics(find.byKey(const Key('expression_endpoint_toe')))
            .value,
        '200%',
      );
      semantics.dispose();
    });
  });
}
