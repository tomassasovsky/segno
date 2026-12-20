import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/control/binding/external_controls.dart';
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
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/model/one_shot.dart';
import 'package:segno/looper/model/overdub_decay.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/looper/view/fx/fx_art_view.dart';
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

/// The effects and parameters a jack's switch drives, under its actions.
void main() {
  late _MockLooperRepository looper;
  late StreamController<LooperState> looperStates;
  late StreamController<void> rigReplaced;
  late SettingsRepository settings;
  late ControlCubit control;
  late RecordSettings record;
  late RecordTimingCubit timing;
  late RecordTiming confirmedTiming;
  late GridDivision rememberedDivision;
  late MockClickTempoSettings tempo;

  const drive = FxSlotTarget(
    address: FxAddress(stage: FxStage.track),
    slotId: 'drive-1',
  );

  setUp(() {
    looper = _MockLooperRepository();
    registerFallbackValue(<FxControlReach>[]);
    when(() => looper.fxReachFits(any())).thenReturn(true);
    confirmedTiming = RecordTiming.immediately;
    rememberedDivision = GridDivision.off;
    when(() => looper.sessionRevision).thenReturn(0);
    when(() => looper.mixGeneration).thenReturn(0);
    when(() => looper.mixSettingsSettled).thenReturn(true);
    when(() => looper.mixRecoveryRequired).thenReturn(false);
    when(() => looper.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => looper.mixSettingsSnapshot)
        .thenReturn(MixSettingsSnapshot(trackLevels: const {0: 0.4, 1: 1}));
    when(() => looper.laneCount(any())).thenReturn(1);
    when(() => looper.inputSetup).thenReturn(const InputSetup.empty());
    looperStates = StreamController<LooperState>.broadcast();
    when(() => looper.looperState).thenAnswer((_) => looperStates.stream);
    when(() => looper.monitorChanges).thenAnswer((_) => const Stream.empty());
    when(() => looper.monitorParamChanges)
        .thenAnswer((_) => const Stream.empty());
    rigReplaced = StreamController<void>.broadcast();
    when(() => looper.rigReplaced).thenAnswer((_) => rigReplaced.stream);
    when(() => looper.masterGain).thenReturn(1);
    when(() => looper.state).thenReturn(
      const LooperState(
        tracks: [Track(volume: 0.4), Track(channel: 1)],
        status: EngineStatus(sampleRate: 48000),
      ),
    );
    when(() => looper.allTrackChains())
        .thenReturn(const {0: FxChainEnvelope()});
    when(() => looper.trackEffects(0)).thenReturn([
      BuiltInEffect(
        type: TrackEffectType.drive,
        slotId: 'drive-1',
        module: 'Overdrive',
      ),
    ]);
    when(() => looper.trackEffects(1)).thenReturn(const []);
    when(() => looper.monitorEffects(any())).thenReturn(const []);
    when(() => looper.laneEffects(any(), any())).thenReturn(const []);
    when(() => looper.outputEffects(any())).thenReturn(const []);
    when(() => looper.allTracksEffects).thenReturn(const []);
    when(() => looper.allMonitors()).thenReturn(const {});
    when(() => looper.allLaneChains()).thenReturn(const {});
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
    when(() => looper.setVolume(any(), channel: any(named: 'channel')))
        .thenReturn(EngineResult.ok);
  });

  setUpAll(() {
    registerFallbackValue(LooperMode.multi);
    registerFallbackValue(RecordTiming.immediately);
    registerFallbackValue(GridDivision.off);
    registerFallbackValue(ClickMode.off);
    registerFallbackValue(RecordStartEditKind.countIn);
    registerFallbackValue(<int, RecordTiming>{});
  });

  tearDown(() async {
    await looperStates.close();
    await rigReplaced.close();
  });

  Future<void> pump(
    WidgetTester tester, {
    ExternalJackSetup? jack,
    double? clickVolume = 1,
    ClickModeSnapshot? clickModeSnapshot,
    RecordStartSnapshot? recordStartSnapshot,
    DecaySnapshot? decaySnapshot,
    OneShotSnapshot? oneShotSnapshot,
    String open = 'pedal_setup_jack_ctrl1',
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
    final pedal = PedalRepository(NoopPedalLink());
    addTearDown(() => unawaited(pedal.dispose()));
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
    final playback = MockDecayPlaybackSettings(
      snapshot: decaySnapshot,
      oneShot: oneShotSnapshot,
    );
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
    final fade = testFadeSettings();
    addTearDown(() => unawaited(fade.close()));
    control = ControlCubit(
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
        decay: playback,
        oneShot: playback,
        recordLength: record,
        recordTiming: timingOwner,
        fade: fade,
      ),
      tunerSettings: TunerSettings(settings: settings),
    );
    final tracks = TracksCubit(settings: settings);
    // unawaited: awaiting a cubit close inside a testWidgets body deadlocks
    // on the binding's stream cancellation (flutter/flutter#139870).
    addTearDown(() => unawaited(control.close()));
    addTearDown(() => unawaited(tracks.close()));
    await control.load();
    if (jack != null) {
      await control.setPedalSetup(
        control.state.pedalSetup.copyWith(
          external: ExternalPedalSetup().withJack(PedalCtrlJack.ctrl1, jack),
        ),
      );
    }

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
            home: const PedalSetupPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key(open)));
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

  Future<void> activate(WidgetTester tester, String key) async {
    final anchor = find.byKey(Key(key));
    final gesture = find.descendant(
      of: anchor,
      matching: find.byType(GestureDetector),
    );
    Focus.of(tester.element(gesture.evaluate().isEmpty ? anchor : gesture))
        .requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
  }

  ExternalControls saved() => control.state.pedalSetup.external
      .forJack(PedalCtrlJack.ctrl1)
      .single
      .controls;

  Future<void> openPicker(WidgetTester tester) async {
    await tap(tester, 'external_add_control');
    await tap(tester, 'expression_kind_recordedTrack');
    await tap(tester, 'expression_destination_track:0');
  }

  testWidgets('an effect is added through its destination, On', (tester) async {
    await pump(tester);
    await openPicker(tester);
    await tap(tester, 'external_pick_${externalControlKey(drive)}');
    await save(tester);
    expect(saved().activations.single, const ExternalActivation(target: drive));
  });

  testWidgets('a removed effect cannot be added from an open picker', (
    tester,
  ) async {
    await pump(tester);
    await openPicker(tester);
    when(() => looper.trackEffects(0)).thenReturn(const []);
    // The repository announces the edit, and the page reads it from there.
    rigReplaced.add(null);
    await tester.pump();
    await tap(tester, 'external_pick_${externalControlKey(drive)}');
    // Refused, so the picker is still open and the switch drives nothing.
    await tap(tester, 'loop_settings_back');
    await tap(tester, 'loop_settings_back');
    expect(find.byKey(const Key('external_controls_empty')), findsOneWidget);
  });

  testWidgets('keyboard opens a destination, picks a control and opens it', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, 'external_add_control');
    await tap(tester, 'expression_kind_recordedTrack');
    await activate(tester, 'expression_destination_track:0');
    await activate(tester, 'external_pick_${externalControlKey(drive)}');
    final tile = find.byKey(
      Key('external_control_${externalControlKey(drive)}'),
    );
    Focus.of(
      tester.element(
        find.descendant(of: tile, matching: find.byType(Material)),
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('external_condition_on')), findsOneWidget);
  });

  testWidgets('its condition changes', (tester) async {
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            activations: const [ExternalActivation(target: drive)],
          ),
        ),
      ),
    );
    await openControl(tester, drive);
    await tap(tester, 'external_condition_released');
    await save(tester);
    expect(saved().activations.single.condition, ExternalCondition.released);
  });

  testWidgets('a latching switch refuses Held and Released', (tester) async {
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          hardware: ExternalSwitchHardware.latching,
          controls: ExternalControls(
            activations: const [ExternalActivation(target: drive)],
          ),
        ),
      ),
    );
    await openControl(tester, drive);
    await tap(tester, 'external_condition_held');
    // Refused, so there is no edit to save: Save stays inert and the stored
    // condition is still On.
    await save(tester);
    expect(saved().activations.single.condition, ExternalCondition.on);
    await openControl(tester, drive);
    final note = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const Key('external_condition_note')),
        matching: find.byType(Text),
      ),
    );
    expect(note.data, 'Held and Released need a momentary switch.');
  });

  testWidgets('a parameter starts at the value it has now, on both sides', (
    tester,
  ) async {
    await pump(tester);
    await openPicker(tester);
    // Track 1's fader, which the rig reports at 40%.
    await tap(
      tester,
      'external_pick_${externalControlKey(const TrackVolumeTarget(0))}',
    );
    await save(tester);
    final parameter = saved().parameters.single;
    expect(parameter.active, closeTo(mixerTravelFor(0.4), 1e-9));
    expect(parameter.inactive, closeTo(mixerTravelFor(0.4), 1e-9));
    verifyNever(() => looper.setVolume(any(), channel: any(named: 'channel')));
  });

  for (final (gain, endpoint) in <(double, double)>[(1, 0.5), (0, 0)]) {
    testWidgets('Click button starts at accepted gain $gain on both sides', (
      tester,
    ) async {
      await pump(tester, clickVolume: gain);
      await tap(tester, 'external_add_control');
      await tap(tester, 'expression_kind_output');
      await tap(tester, 'expression_destination_click');
      await tap(
        tester,
        'external_pick_${externalControlKey(const ClickVolumeTarget())}',
      );
      await save(tester);
      final parameter = saved().parameters.single;
      expect(parameter.target, const ClickVolumeTarget());
      expect(parameter.active, endpoint);
      expect(parameter.inactive, endpoint);
      verifyNever(() => looper.setClickVolume(any()));
    });
  }

  testWidgets('Decay button starts at accepted default with no audio preview', (
    tester,
  ) async {
    await pump(
      tester,
      decaySnapshot: DecaySnapshot(
        defaultPercent: 40,
        trackOverrides: const {0: 0},
      ),
    );
    await tap(tester, 'external_add_control');
    await tap(tester, 'expression_kind_loopControls');
    await tap(tester, 'expression_destination_loop:defaults');
    await tap(
      tester,
      'external_pick_${externalControlKey(const DefaultDecayTarget())}',
    );
    await save(tester);
    final parameter = saved().parameters.single;
    expect(parameter.target, const DefaultDecayTarget());
    expect((parameter.active, parameter.inactive), (0.4, 0.4));
    verifyNever(() => looper.setOverdubDecay(any()));
  });

  testWidgets('Hear click button starts at accepted choice on both sides', (
    tester,
  ) async {
    await pump(
      tester,
      clickModeSnapshot: const ClickModeSnapshot(
        mode: ClickMode.recFirst,
        captureLocked: false,
      ),
    );
    await tap(tester, 'external_add_control');
    await tap(tester, 'expression_kind_loopControls');
    await tap(tester, 'expression_destination_loop:defaults');
    await tap(
      tester,
      'external_pick_${externalControlKey(const ClickModeValueTarget())}',
    );
    await openControl(tester, const ClickModeValueTarget());
    expect(
      find.byKey(const Key('external_value_active_recFirst')),
      findsOneWidget,
    );
    await tap(tester, 'external_value_active_playRec');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await save(tester);
    var parameter = saved().parameters.single;
    expect(parameter.target, const ClickModeValueTarget());
    expect((parameter.active, parameter.inactive), (1 / 3, 1 / 3));
    await openControl(tester, const ClickModeValueTarget());
    await tap(tester, 'external_value_active_playRec');
    await save(tester);
    parameter = saved().parameters.single;
    expect((parameter.active, parameter.inactive), (1.0, 1 / 3));
    verifyNever(() => tempo.setClickMode(any()));
    verifyNever(() => looper.setClickMode(any()));
  });

  testWidgets(
    'Count-in button starts at accepted 2 bars and edits draft only',
    (tester) async {
      await pump(
        tester,
        recordStartSnapshot: RecordStartSnapshot(
          settings: RecordStartSettings(countInBars: 2, soundStart: false),
          captureLocked: false,
        ),
      );
      await tap(tester, 'external_add_control');
      await tap(tester, 'expression_kind_loopControls');
      await tap(tester, 'expression_destination_loop:defaults');
      await tap(
        tester,
        'external_pick_${externalControlKey(const CountInValueTarget())}',
      );
      await openControl(tester, const CountInValueTarget());
      await tap(tester, 'external_value_active_4');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await save(tester);
      var parameter = saved().parameters.single;
      expect(parameter.target, const CountInValueTarget());
      expect((parameter.active, parameter.inactive), (2 / 3, 2 / 3));
      await openControl(tester, const CountInValueTarget());
      await tap(tester, 'external_value_active_4');
      await save(tester);
      parameter = saved().parameters.single;
      expect((parameter.active, parameter.inactive), (1.0, 2 / 3));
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

  testWidgets('capture keeps Count-in row but disables its endpoints', (
    tester,
  ) async {
    await pump(
      tester,
      recordStartSnapshot: RecordStartSnapshot(
        settings: RecordStartSettings(countInBars: 0, soundStart: true),
        captureLocked: true,
      ),
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            parameters: [
              ExternalParameter(
                target: const CountInValueTarget(),
                active: 0.8,
                inactive: 0.2,
              ),
            ],
          ),
        ),
      ),
    );
    expect(saved().parameters.single.target, const CountInValueTarget());
    await openControl(tester, const CountInValueTarget());
    expect(
      find.text('Recording start cannot change during capture.'),
      findsWidgets,
    );
    expect(
      tester
          .widget<LoopChoiceButton>(
            find.byKey(const Key('external_value_active_4')),
          )
          .enabled,
      isFalse,
    );
  });

  testWidgets('capture retains Hear click row but disables both endpoints', (
    tester,
  ) async {
    await pump(
      tester,
      clickModeSnapshot: const ClickModeSnapshot(
        mode: ClickMode.off,
        captureLocked: true,
      ),
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            parameters: [
              ExternalParameter(
                target: const ClickModeValueTarget(),
                active: 0.8,
                inactive: 0.2,
              ),
            ],
          ),
        ),
      ),
    );
    expect(saved().parameters.single.target, const ClickModeValueTarget());
    await openControl(tester, const ClickModeValueTarget());
    expect(find.text('Finish recording to change Hear click.'), findsWidgets);
    expect(
      tester
          .widget<LoopChoiceButton>(
            find.byKey(const Key('external_value_active_playRec')),
          )
          .enabled,
      isFalse,
    );
    expect(find.byKey(const Key('external_remove_control')), findsOneWidget);
  });

  for (final once in [false, true]) {
    testWidgets('Loop/Once button starts at accepted $once on both sides', (
      tester,
    ) async {
      await pump(
        tester,
        oneShotSnapshot: OneShotSnapshot(
          defaultOneShot: once,
          trackOverrides: const {},
        ),
      );
      await tap(tester, 'external_add_control');
      await tap(tester, 'expression_kind_loopControls');
      await tap(tester, 'expression_destination_loop:defaults');
      await tap(
        tester,
        'external_pick_${externalControlKey(const DefaultOneShotTarget())}',
      );
      await save(tester);
      final parameter = saved().parameters.single;
      expect(parameter.target, const DefaultOneShotTarget());
      expect((parameter.active, parameter.inactive), once ? (1, 1) : (0, 0));
      await openControl(tester, const DefaultOneShotTarget());
      await tap(
        tester,
        once ? 'external_value_active_loop' : 'external_value_active_once',
      );
      expect(saved().parameters.single.active, once ? 1 : 0);
      await save(tester);
      expect(saved().parameters.single.active, once ? 0 : 1);
      expect(saved().parameters.single.inactive, once ? 1 : 0);
      verifyNever(
        () => looper.setOneShotSnapshot(
          defaultOneShot: any(named: 'defaultOneShot'),
          trackOverrides: any(named: 'trackOverrides'),
          released: any(named: 'released'),
        ),
      );
    });
  }

  testWidgets('Loop/Once endpoint Escape and Cancel preserve saved choice', (
    tester,
  ) async {
    await pump(
      tester,
      oneShotSnapshot: OneShotSnapshot(
        defaultOneShot: false,
        trackOverrides: const {},
      ),
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            parameters: [
              ExternalParameter(
                target: const DefaultOneShotTarget(),
                active: 0,
                inactive: 0,
              ),
            ],
          ),
        ),
      ),
    );
    await openControl(tester, const DefaultOneShotTarget());
    await tap(tester, 'external_value_active_once');
    expect(saved().parameters.single.active, 0);
    expect(
      tester
          .widget<LoopChoiceButton>(
            find.byKey(const Key('external_value_active_once')),
          )
          .selected,
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<LoopChoiceButton>(
            find.byKey(const Key('external_value_active_loop')),
          )
          .selected,
      isTrue,
    );
    await tap(tester, 'external_value_active_once');
    await cancel(tester);
    expect(saved().parameters.single.active, 0);
    verifyNever(
      () => looper.setOneShotSnapshot(
        defaultOneShot: any(named: 'defaultOneShot'),
        trackOverrides: any(named: 'trackOverrides'),
        released: any(named: 'released'),
      ),
    );
  });

  testWidgets('unavailable Loop/Once row repairs without changing endpoints', (
    tester,
  ) async {
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            parameters: [
              ExternalParameter(
                target: const DefaultOneShotTarget(),
                active: 1,
                inactive: 0,
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Unavailable'), findsOneWidget);
    await openControl(tester, const DefaultOneShotTarget());
    await tap(tester, 'external_change_control');
    await tap(tester, 'expression_kind_recordedTrack');
    await tap(tester, 'expression_destination_track:0');
    await tap(
      tester,
      'external_pick_${externalControlKey(const TrackVolumeTarget(0))}',
    );
    expect(saved().parameters.single.target, const DefaultOneShotTarget());
    await save(tester);
    final repaired = saved().parameters.single;
    expect(repaired.target, const TrackVolumeTarget(0));
    expect((repaired.active, repaired.inactive), (1, 0));
  });

  testWidgets('Cancel drops the new Click button without writing audio', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, 'external_add_control');
    await tap(tester, 'expression_kind_output');
    await tap(tester, 'expression_destination_click');
    await tap(
      tester,
      'external_pick_${externalControlKey(const ClickVolumeTarget())}',
    );
    await cancel(tester);
    expect(saved().parameters, isEmpty);
    verifyNever(() => looper.setClickVolume(any()));
  });

  testWidgets('Click owner disappearing during a picker adds no guessed zero', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, 'external_add_control');
    await tap(tester, 'expression_kind_output');
    await tap(tester, 'expression_destination_click');
    when(() => tempo.clickVolume).thenReturn(null);
    tempo.publish();
    await tap(
      tester,
      'external_pick_${externalControlKey(const ClickVolumeTarget())}',
    );
    // Refused, so the picker is still open and the switch drives nothing.
    await tap(tester, 'loop_settings_back');
    await tap(tester, 'loop_settings_back');
    expect(find.byKey(const Key('external_controls_empty')), findsOneWidget);
    verifyNever(() => looper.setClickVolume(any()));
  });

  testWidgets('retained Click button is unavailable without its owner', (
    tester,
  ) async {
    await pump(
      tester,
      clickVolume: null,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            parameters: [
              ExternalParameter(
                target: const ClickVolumeTarget(),
                active: 0.8,
                inactive: 0.2,
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Unavailable'), findsOneWidget);
    await openControl(tester, const ClickVolumeTarget());
    expect(find.byKey(const Key('external_change_control')), findsOneWidget);
    expect(saved().parameters.single.target, const ClickVolumeTarget());
    await tap(tester, 'external_change_control');
    await tap(tester, 'expression_kind_recordedTrack');
    await tap(tester, 'expression_destination_track:0');
    await tap(
      tester,
      'external_pick_${externalControlKey(const TrackVolumeTarget(0))}',
    );
    expect(saved().parameters.single.target, const ClickVolumeTarget());
    await save(tester);
    final repaired = saved().parameters.single;
    expect(repaired.target, const TrackVolumeTarget(0));
    expect((repaired.active, repaired.inactive), (0.8, 0.2));
  });

  testWidgets('moving a value edits the mapping and writes nothing', (
    tester,
  ) async {
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            parameters: [
              ExternalParameter(
                target: const TrackVolumeTarget(0),
                active: 0.4,
                inactive: 0.4,
              ),
            ],
          ),
        ),
      ),
    );
    await openControl(tester, const TrackVolumeTarget(0));
    final slider = find.byKey(const Key('external_value_active'));
    await tester.tapAt(tester.getCenter(slider));
    // A single tap lands once no second one came.
    await tester.pump(const Duration(milliseconds: 400));
    await save(tester);
    expect(saved().parameters.single.active, closeTo(0.5, 0.02));
    verifyNever(() => looper.setVolume(any(), channel: any(named: 'channel')));
  });

  testWidgets('a double tap puts a value back where adding it starts', (
    tester,
  ) async {
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            parameters: [
              ExternalParameter(
                target: const TrackVolumeTarget(0),
                active: 0.9,
                inactive: 0.2,
              ),
            ],
          ),
        ),
      ),
    );
    // Track 1's fader, which the rig reports at 40%.
    final now = closeTo(mixerTravelFor(0.4), 1e-9);
    await openControl(tester, const TrackVolumeTarget(0));
    await doubleTap(tester, find.byKey(const Key('external_value_active')));
    await save(tester);
    expect(saved().parameters.single.active, now);
    expect(saved().parameters.single.inactive, 0.2);

    await openControl(tester, const TrackVolumeTarget(0));
    await doubleTap(tester, find.byKey(const Key('external_value_inactive')));
    await save(tester);
    expect(saved().parameters.single.inactive, now);
    verifyNever(() => looper.setVolume(any(), channel: any(named: 'channel')));
  });

  testWidgets('Escape restores an unfinished button endpoint draft', (
    tester,
  ) async {
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            parameters: [
              ExternalParameter(
                target: const TrackVolumeTarget(0),
                active: 0.4,
                inactive: 0.4,
              ),
            ],
          ),
        ),
      ),
    );
    await openControl(tester, const TrackVolumeTarget(0));
    final slider = find.byKey(const Key('external_value_active'));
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
    expect(tester.widget<LoopSlider>(slider).value, closeTo(0.41, 1e-9));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(tester.widget<LoopSlider>(slider).value, closeTo(0.4, 1e-9));
    await save(tester);
    expect(saved().parameters.single.active, closeTo(0.4, 1e-9));
  });

  testWidgets('a pan reads as a placement', (tester) async {
    const target = TrackPanTarget(0);
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            parameters: [
              ExternalParameter(target: target, active: 0.5, inactive: 0),
            ],
          ),
        ),
      ),
    );
    await openControl(tester, target);
    String label(String key) =>
        tester.widget<AppText>(find.byKey(Key(key))).data!;
    expect(label('external_value_active_label'), 'Center');
    expect(label('external_value_inactive_label'), '100% left');
  });

  testWidgets('removing a control drops it', (tester) async {
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            activations: const [ExternalActivation(target: drive)],
          ),
        ),
      ),
    );
    await openControl(tester, drive);
    await tap(tester, 'external_remove_control');
    await save(tester);
    expect(saved().isEmpty, isTrue);
  });

  testWidgets('a row draws its pedal, and a fader row draws none', (
    tester,
  ) async {
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            activations: const [ExternalActivation(target: drive)],
            parameters: [
              ExternalParameter(
                target: const TrackVolumeTarget(0),
                active: 1,
                inactive: 0,
              ),
            ],
          ),
        ),
      ),
    );
    final art = find.byKey(const Key('control_row_art'));
    expect(art, findsOne, reason: 'the effect has a picture; the fader not');
    expect(
      tester.widget<FxArtView>(art).art,
      isA<FxPedalPicture>().having(
        (p) => p.effect.module,
        'module',
        'Overdrive',
      ),
    );
  });

  testWidgets('an effect the rig has lost keeps its row and says so', (
    tester,
  ) async {
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            activations: const [
              ExternalActivation(
                target: FxSlotTarget(
                  address: FxAddress(stage: FxStage.track),
                  slotId: 'vanished',
                ),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Unavailable'), findsOneWidget);
  });

  testWidgets('a missing effect can be repointed with its rule intact', (
    tester,
  ) async {
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            activations: const [
              ExternalActivation(
                target: FxSlotTarget(
                  address: FxAddress(stage: FxStage.track),
                  slotId: 'vanished',
                ),
                condition: ExternalCondition.off,
              ),
            ],
          ),
        ),
      ),
    );
    await openControl(
      tester,
      const FxSlotTarget(
        address: FxAddress(stage: FxStage.track),
        slotId: 'vanished',
      ),
    );
    expect(find.byKey(const Key('external_change_control')), findsOneWidget);
    await tap(tester, 'external_change_control');
    await tap(tester, 'expression_kind_recordedTrack');
    await tap(tester, 'expression_destination_track:0');
    await tap(tester, 'external_pick_${externalControlKey(drive)}');
    await save(tester);
    expect(saved().activations.single.target, drive);
    expect(saved().activations.single.condition, ExternalCondition.off);
  });

  testWidgets('a missing parameter can be repointed without resetting values', (
    tester,
  ) async {
    await pump(
      tester,
      jack: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            parameters: [
              ExternalParameter(
                target: const TrackVolumeTarget(9),
                active: 0.8,
                inactive: 0.2,
                condition: ExternalValueCondition.heldReleased,
              ),
            ],
          ),
        ),
      ),
    );
    await openControl(tester, const TrackVolumeTarget(9));
    await tap(tester, 'external_change_control');
    await tap(tester, 'expression_kind_recordedTrack');
    await tap(tester, 'expression_destination_track:0');
    await tap(
      tester,
      'external_pick_${externalControlKey(const TrackVolumeTarget(0))}',
    );
    await save(tester);
    final repaired = saved().parameters.single;
    expect(repaired.target, const TrackVolumeTarget(0));
    expect(repaired.active, 0.8);
    expect(repaired.inactive, 0.2);
    expect(repaired.condition, ExternalValueCondition.heldReleased);
  });

  testWidgets('Back steps out of the picker before leaving', (tester) async {
    await pump(tester);
    await openPicker(tester);
    // From one destination's controls, Back returns to the destinations...
    await tap(tester, 'loop_settings_back');
    expect(find.byKey(const Key('expression_kind_recordedTrack')), findsOne);
    // ...then out of the picker, still on the page and its draft.
    await tap(tester, 'loop_settings_back');
    expect(find.byKey(const Key('external_add_control')), findsOne);
    expect(find.byKey(const Key('external_controls_empty')), findsOne);
    expect(find.byKey(const Key('pedal_setup_page')), findsOne);
  });

  group('the nine places', () {
    /// A switch that sets [count] track faders.
    ExternalJackSetup faders(int count) => ExternalJackSetup(
      single: ExternalSwitchSetup(
        controls: ExternalControls(
          parameters: [
            for (var track = 0; track < count; track++)
              ExternalParameter(
                target: TrackVolumeTarget(track),
                active: 1,
                inactive: 0,
              ),
          ],
        ),
      ),
    );

    Finder fader(int track) {
      final id = externalControlKey(TrackVolumeTarget(track));
      return find.byKey(Key('external_control_$id'));
    }

    /// The tracks whose faders show, in order.
    List<int> shown(WidgetTester tester) => [
      for (var track = 0; track < 20; track++)
        if (fader(track).evaluate().isNotEmpty) track,
    ];

    final more = find.byKey(const Key('pedal_controls_more'));

    testWidgets('nine controls fill them, with nothing more to show', (
      tester,
    ) async {
      await pump(tester, jack: faders(9));
      expect(shown(tester), [for (var i = 0; i < 9; i++) i]);
      expect(more, findsNothing);
      expect(find.text('Controls · 9', findRichText: true), findsOneWidget);
    });

    testWidgets('a tenth gives the ninth place to the rest', (tester) async {
      await pump(tester, jack: faders(10));
      expect(shown(tester), [for (var i = 0; i < 8; i++) i]);
      expect(
        find.descendant(of: more, matching: find.text('2 more')),
        findsOneWidget,
      );
      await tap(tester, 'pedal_controls_more');
      expect(shown(tester), [8, 9]);
      expect(
        find.descendant(of: more, matching: find.text('Back to the first 8')),
        findsOneWidget,
      );
      await tap(tester, 'pedal_controls_more');
      expect(shown(tester), [for (var i = 0; i < 8; i++) i]);
    });

    testWidgets('seventeen take three pages', (tester) async {
      await pump(tester, jack: faders(17));
      expect(
        find.descendant(of: more, matching: find.text('9 more')),
        findsOneWidget,
      );
      await tap(tester, 'pedal_controls_more');
      expect(shown(tester), [for (var i = 8; i < 16; i++) i]);
      expect(
        find.descendant(of: more, matching: find.text('1 more')),
        findsOneWidget,
      );
      await tap(tester, 'pedal_controls_more');
      expect(shown(tester), [16]);
      await tap(tester, 'pedal_controls_more');
      expect(shown(tester).first, 0);
    });

    testWidgets('removing the last one of a page shows the page before', (
      tester,
    ) async {
      await pump(tester, jack: faders(17));
      await tap(tester, 'pedal_controls_more');
      await tap(tester, 'pedal_controls_more');
      await openControl(tester, const TrackVolumeTarget(16));
      await tap(tester, 'external_remove_control');
      expect(shown(tester), [for (var i = 8; i < 16; i++) i]);
    });

    testWidgets('a control just added is among those showing', (tester) async {
      await pump(
        tester,
        jack: ExternalJackSetup(
          single: ExternalSwitchSetup(
            controls: ExternalControls(
              parameters: [
                for (var track = 1; track < 10; track++)
                  ExternalParameter(
                    target: TrackVolumeTarget(track),
                    active: 1,
                    inactive: 0,
                  ),
              ],
            ),
          ),
        ),
      );
      await openPicker(tester);
      await tap(
        tester,
        'external_pick_${externalControlKey(const TrackVolumeTarget(0))}',
      );
      // The tenth: it is on the second page, which is the one showing.
      expect(shown(tester), [0, 9]);
    });
  });

  testWidgets('one Save stores a pedal change and a jack change', (
    tester,
  ) async {
    await pump(tester);
    await openPicker(tester);
    await tap(tester, 'external_pick_${externalControlKey(drive)}');
    await tap(tester, 'pedal_setup_cap_mode');
    await tap(tester, 'pedal_setup_press');
    await tap(tester, 'pedal_choice_mode_fx');
    expect(saved().isEmpty, isTrue);

    await save(tester);
    expect(control.state.pedalSetup.modePress, InteractionMode.fx);
    expect(saved().activations.single.target, drive);
    expect(
      PedalSetup.decode((await settings.loadPedalSetup())!),
      control.state.pedalSetup,
    );
  });

  testWidgets('one Cancel drops both', (tester) async {
    await pump(tester);
    await openPicker(tester);
    await tap(tester, 'external_pick_${externalControlKey(drive)}');
    await tap(tester, 'pedal_setup_cap_mode');
    await tap(tester, 'pedal_setup_press');
    await tap(tester, 'pedal_choice_mode_fx');

    await cancel(tester);
    expect(control.state.pedalSetup.modePress, InteractionMode.mute);
    await tap(tester, 'pedal_setup_jack_ctrl1');
    expect(find.byKey(const Key('external_controls_empty')), findsOneWidget);
  });

  testWidgets('a Save over the processing limit says so, keeps the draft', (
    tester,
  ) async {
    await pump(tester);
    await openPicker(tester);
    await tap(tester, 'external_pick_${externalControlKey(drive)}');
    when(() => looper.fxReachFits(any())).thenReturn(false);
    await save(tester);
    expect(find.byKey(const Key('pedal_setup_over_budget')), findsOneWidget);
    expect(saved().isEmpty, isTrue);
    expect(
      find.byKey(Key('external_control_${externalControlKey(drive)}')),
      findsOneWidget,
    );

    // With room again, the same draft saves.
    when(() => looper.fxReachFits(any())).thenReturn(true);
    await save(tester);
    expect(find.byKey(const Key('pedal_setup_over_budget')), findsNothing);
    expect(saved().activations.single.target, drive);
  });

  testWidgets('taking the control off clears the processing limit message', (
    tester,
  ) async {
    await pump(tester);
    await openPicker(tester);
    await tap(tester, 'external_pick_${externalControlKey(drive)}');
    when(() => looper.fxReachFits(any())).thenReturn(false);
    await save(tester);
    expect(find.byKey(const Key('pedal_setup_over_budget')), findsOneWidget);

    await tap(tester, 'external_control_${externalControlKey(drive)}');
    await tap(tester, 'external_remove_control');
    expect(find.byKey(const Key('pedal_setup_over_budget')), findsNothing);
  });

  group("a built-in pedal's FX mode Controls (SEG-197)", () {
    const stop = PedalBindingKey(button: PedalButton.stop);
    const track0 = FxChainTarget(FxAddress(stage: FxStage.track));

    String heading(WidgetTester tester) => tester
        .widget<Text>(
          find.descendant(
            of: find.byKey(const Key('pedal_controls_heading')),
            matching: find.byType(Text),
          ),
        )
        .textSpan!
        .toPlainText();

    testWidgets("a new console's track pedal shows its own track chain", (
      tester,
    ) async {
      await pump(tester, open: 'pedal_setup_cap_track1');
      expect(
        find.byKey(Key('external_control_${externalControlKey(track0)}')),
        findsOneWidget,
      );
      expect(heading(tester), 'Controls · FX mode · 1');
    });

    testWidgets('Stop starts empty, and its first control is added and '
        'saved', (tester) async {
      await pump(tester, open: 'pedal_setup_cap_stop');
      expect(find.byKey(const Key('external_controls_empty')), findsOneWidget);
      expect(
        find.text('Choose what this pedal controls in FX mode.'),
        findsOneWidget,
      );
      expect(heading(tester), 'Controls · FX mode');

      await openPicker(tester);
      await tap(tester, 'external_pick_${externalControlKey(drive)}');
      expect(heading(tester), 'Controls · FX mode · 1');
      await save(tester);

      final saved = control.state.pedalSetup.fxControls[stop];
      expect(
        saved?.activations.single,
        const ExternalActivation(target: drive),
      );
      expect(
        PedalSetup.decode((await settings.loadPedalSetup())!).fxControls[stop],
        saved,
      );
    });

    testWidgets('a control that would not fit is refused at Add, with the '
        'processing limit message', (tester) async {
      await pump(tester, open: 'pedal_setup_cap_stop');
      final before = control.state.pedalSetup;
      when(() => looper.fxReachFits(any())).thenReturn(false);

      await openPicker(tester);
      await tap(tester, 'external_pick_${externalControlKey(drive)}');

      expect(find.byKey(const Key('pedal_setup_over_budget')), findsOneWidget);
      await tap(tester, 'pedal_setup_cap_stop');
      expect(find.byKey(const Key('external_controls_empty')), findsOneWidget);
      expect(control.state.pedalSetup, before);
    });
  });
}
