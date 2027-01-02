// The harness the External pedals screenshot test uses, shared by the
// External pedals and Custom setup tests (SEG-238).

import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/control.dart';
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
import 'package:segno/looper/model/overdub_decay.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/mock_click_tempo_settings.dart';
import '../../helpers/mock_decay_playback_settings.dart';
import '../../helpers/standard_palettes.dart';
import '../../helpers/test_log.dart';
import '../../instruments/helpers/instruments_rig.dart';

class MockLooperRepository extends Mock implements LooperRepository;

/// A rig with a fake pedal link, its cubits, and [pump] to show a page.
class ExternalHarness {
  late MockLooperRepository looper;
  late StreamController<LooperState> looperStates;
  late SettingsRepository settings;
  late RecordSettings record;
  late RecordTimingCubit timing;
  late RecordTiming confirmedTiming;
  late GridDivision rememberedDivision;
  late FakePedalLink transport;
  late PedalRepository pedal;
  late ControlCubit control;
  late PedalCubit pedalCubit;

  /// Registers the set-up and tear-down of every test.
  void register() {
    setUp(() {
      looper = MockLooperRepository();
      registerFallbackValue(<int>{});
      registerFallbackValue(<FxControlReach>[]);
      when(() => looper.fxReachFits(any())).thenReturn(true);
      confirmedTiming = RecordTiming.immediately;
      rememberedDivision = GridDivision.off;
      when(() => looper.sessionRevision).thenReturn(0);
      when(() => looper.bounceRevision).thenReturn(0);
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
      when(() => looper.setTakeSnap(enabled: any(named: 'enabled')))
          .thenReturn(EngineResult.ok);
      when(() => looper.setRhythmTracks(any())).thenReturn(EngineResult.ok);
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
      resetSegnoNavigatorForTest();
      await looperStates.close();
    });
  }

  Future<void> pump(
    WidgetTester tester, {
    required Widget home,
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
    pedalCubit = PedalCubit(pedal: pedal);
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
            navigatorKey: segnoNavigatorKey,
            debugShowCheckedModeBanner: false,
            locale: locale,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              fontFamily: SurfaceTheme.displayFont,
              extensions: [
                ...standardPalettes,
                SurfaceTheme.dark,
                routingGraphThemeFromSurface(SurfaceTheme.dark),
                SpacingTheme.standard,
                NoticeTheme.standard,
              ],
            ),
            home: home,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Says hello as a pedal board, so readings count.
  void connect() {
    if (pedal.status != PedalLinkStatus.connected) transport.hello();
  }

  /// Sends one reading of [jack]'s [contact].
  void reading(
    PedalCtrlJack jack, {
    required PedalCtrlKind kind,
    required int value,
    PedalCtrlContact contact = PedalCtrlContact.tip,
  }) {
    connect();
    transport.emit(
      CtrlMessage(jack: jack, kind: kind, value: value, contact: contact),
    );
  }

  /// Ends the live hello watchdog before Flutter checks for leaked timers.
  void end() => unawaited(pedal.dispose());
}
