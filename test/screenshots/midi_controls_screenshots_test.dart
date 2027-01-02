@Tags(['screenshots'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:controller_repository/controller_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/audio_setup/cubit/midi_setup_cubit.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/midi_controls/midi_controls_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/cubit/fade_durations_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/playback_options_cubit.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/cubit/record_timing_cubit.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/click_mode.dart';
import 'package:segno/looper/model/one_shot.dart';
import 'package:segno/looper/model/overdub_decay.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/mock_click_tempo_settings.dart';
import '../helpers/mock_decay_playback_settings.dart';
import '../helpers/mock_midi_sync.dart';
import '../helpers/standard_palettes.dart';
import '../helpers/test_log.dart';

class _MockLooper extends Mock implements LooperRepository;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockMidiDevices extends Mock implements MidiDeviceRepository;

class _Store extends FakeKeyValueStore {
  Completer<void>? gate;
  bool refuse = false;

  @override
  Future<void> setString(String key, String value) async {
    if (key == 'midi.configuration') {
      await gate?.future;
      if (refuse) throw const FileSystemException('disk full');
    }
    await super.setString(key, value);
  }
}

final _source = MidiSource(
  device: 'usb',
  kind: ControllerSourceKind.midiCc,
  number: 21,
  channel: 0,
);

MidiMapping _mapping() => MidiMapping(
  id: 'm1',
  source: _source,
  behavior: MidiBehavior.continuous,
  controls: [
    MidiParameterControl(
      key: const TrackVolumeTarget(0).canonicalString(),
      low: 0.2,
      high: 0.8,
    ),
  ],
);

/// The mapping the board draws: CC 22, all channels, one full level range.
MidiMapping _boardMapping() => MidiMapping(
  id: 'm1',
  source: MidiSource(
    device: 'usb',
    kind: ControllerSourceKind.midiCc,
    number: 22,
  ),
  behavior: MidiBehavior.continuous,
  controls: [
    MidiParameterControl(
      key: const TrackVolumeTarget(0).canonicalString(),
      low: 0,
      high: const TrackVolumeTarget(0).mappingTop,
    ),
  ],
);

/// Several destinations of every shape.
MidiMapping _fullMapping() => MidiMapping(
  id: 'full',
  source: _source,
  behavior: MidiBehavior.continuous,
  controls: [
    MidiParameterControl(
      key: const TrackVolumeTarget(0).canonicalString(),
      low: 0.2,
      high: 0.8,
    ),
    MidiParameterControl(
      key: const FxChainTarget(FxAddress(stage: FxStage.track))
          .canonicalString(),
      low: 0,
      high: 1,
    ),
    MidiParameterControl(
      key: const DefaultDecayTarget().canonicalString(),
      low: 0,
      high: 1,
    ),
    MidiParameterControl(key: 'retired:parameter', low: 0.3, high: 0.7),
  ],
);

const _connection = MidiConnection(
  devices: [MidiDevice(id: 'usb', name: 'USB controller')],
  open: {'usb'},
  selectedId: 'usb',
  selectedName: 'USB controller',
);

/// Images of the real MIDI screens for review. CI renders them into the
/// `screenshots` artifact; nothing compares pixels.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });
  late _MockLooper looper;
  late _MockMidiDevices devices;
  late StreamController<LooperState> looperStates;
  late StreamController<MidiConnection> connections;
  late StreamController<MidiInputMessage> messages;
  late _Store store;
  late ControlCubit control;
  late RecordSettings record;
  late RecordTimingCubit timing;
  late RecordTiming confirmedTiming;
  late GridDivision rememberedDivision;

  setUp(() {
    looper = _MockLooper();
    devices = _MockMidiDevices();
    looperStates = StreamController<LooperState>.broadcast();
    connections = StreamController<MidiConnection>.broadcast();
    messages = StreamController<MidiInputMessage>.broadcast();
    store = _Store();
    confirmedTiming = RecordTiming.immediately;
    rememberedDivision = GridDivision.off;
    when(() => looper.looperState).thenAnswer((_) => looperStates.stream);
    when(() => looper.monitorChanges).thenAnswer((_) => const Stream.empty());
    when(() => looper.monitorParamChanges)
        .thenAnswer((_) => const Stream.empty());
    when(() => looper.rigReplaced).thenAnswer((_) => const Stream.empty());
    when(() => looper.masterGain).thenReturn(1);
    when(() => looper.state).thenReturn(
      LooperState(
        tracks: [for (var i = 0; i < 8; i++) Track(channel: i)],
        status: const EngineStatus(sampleRate: 48000),
      ),
    );
    when(() => looper.sessionRevision).thenReturn(1);
    when(() => looper.bounceRevision).thenReturn(0);
    when(() => looper.mixGeneration).thenReturn(1);
    when(() => looper.laneCount(any())).thenReturn(1);
    when(() => looper.inputSetup).thenReturn(const InputSetup.empty());
    when(() => looper.mixSettingsSnapshot).thenReturn(MixSettingsSnapshot());
    when(() => looper.fxRecipesSettled).thenReturn(true);
    when(() => looper.mixSettingsSettled).thenReturn(true);
    when(() => looper.mixRecoveryRequired).thenReturn(false);
    when(() => looper.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => looper.allMonitors()).thenReturn(const {});
    when(() => looper.allLaneChains()).thenReturn(const {});
    when(() => looper.allTracksEffects).thenReturn(const []);
    when(() => looper.outputEffects(any())).thenReturn(const []);
    when(() => looper.trackEffects(any())).thenReturn(const []);
    when(() => looper.allTrackChains())
        .thenReturn(const {0: FxChainEnvelope()});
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
    when(() => devices.connection).thenReturn(_connection);
    when(() => devices.sessions)
        .thenReturn(const {'usb': MidiInputSession('usb', 1)});
    when(() => devices.connections).thenAnswer((_) => connections.stream);
    when(() => devices.messages).thenAnswer((_) => messages.stream);
    when(() => devices.activity).thenAnswer((_) => const Stream<void>.empty());
    when(() => devices.select(any())).thenAnswer((_) async {});
  });

  setUpAll(() {
    registerFallbackValue(<int>{});
    registerFallbackValue(LooperMode.multi);
    registerFallbackValue(RecordTiming.immediately);
    registerFallbackValue(GridDivision.off);
    registerFallbackValue(<int, RecordTiming>{});
  });

  tearDown(() async {
    await looperStates.close();
    await connections.close();
    await messages.close();
  });

  Future<void> pump(
    WidgetTester tester, {
    bool seeded = false,
    bool malformed = false,
    bool routeEntry = false,
    MidiMapping? savedMapping,
    MidiMapping? extra,
    OneShotSnapshot? oneShotSnapshot,
    RecordStartSnapshot? recordStartSnapshot,
    ClickModeSnapshot? clickModeSnapshot,
    bool sheet = false,
    Locale? locale,
    TransportState transport = const TransportState(),
    MidiSyncSettings midiSync = const MidiSyncSettings(),
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    // The Learn row's dot moves for as long as it listens.
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final settings = SettingsRepository(store: store);
    await settings.restoreRecordTimingCheckpoint((
      quantize: false,
      division: GridDivision.off.code,
      trackOverrides: {},
    ));
    if (malformed) {
      await store.setString('midi.configuration', '{bad json');
    }
    if (seeded || savedMapping != null) {
      await settings.saveMidiConfiguration(
        jsonEncode({
          'version': 1,
          'enabled': true,
          'mappings': [(savedMapping ?? _mapping()).toJson(), ?extra?.toJson()],
        }),
      );
    }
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
    final mix = testMixSettings(looper, settings: settings);
    addTearDown(() => unawaited(mix.close()));
    final tempo = MockClickTempoSettings();
    when(() => tempo.recordStartSnapshot).thenReturn(recordStartSnapshot);
    when(() => tempo.clickModeSnapshot).thenReturn(clickModeSnapshot);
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
    when(() => tempo.clickVolumeLifetime)
        .thenReturn((sessionRevision: 1, mixGeneration: 1));
    final fade = testFadeSettings();
    addTearDown(() => unawaited(fade.close()));
    control = ControlCubit(
      sessions: SessionControls(),
      log: silentLog,
      looper: looper,
      pedal: pedal,
      settings: settings,
      performance: performance,
      mixSettings: mix,
      fxPersistence: FxChainPersistence(looper: looper),
      midiDevices: devices,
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
      ),
      tunerSettings: TunerSettings(settings: settings),
    );
    // The page reads the clock's tempo from here.
    final looperBloc = _MockLooperBloc();
    whenListen(
      looperBloc,
      const Stream<LooperState>.empty(),
      initialState: LooperState(transport: transport),
    );
    final tracks = TracksCubit(settings: settings);
    final midi = MidiSetupCubit(repository: devices);
    addTearDown(() => unawaited(control.close()));
    addTearDown(() => unawaited(tracks.close()));
    addTearDown(() => unawaited(midi.close()));
    await control.load();
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<LooperRepository>.value(value: looper),
          RepositoryProvider<FadeSettings>.value(value: fade),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider.value(value: control),
            BlocProvider.value(value: tracks),
            BlocProvider.value(value: midi),
            BlocProvider.value(value: mockMidiSync(midiSync)),
            BlocProvider<LooperBloc>.value(value: looperBloc),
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
            navigatorKey: routeEntry ? segnoNavigatorKey : null,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              fontFamily: SurfaceTheme.displayFont,
              brightness: Brightness.dark,
              extensions: [
                ...standardPalettes,
                SurfaceTheme.dark,
                routingGraphThemeFromSurface(SurfaceTheme.dark),
                SpacingTheme.standard,
                NoticeTheme.standard,
              ],
            ),
            home: routeEntry
                ? const Scaffold(body: Text('Stage root'))
                : sheet
                ? const SetupSheetPage(child: MidiControlsPage())
                : const MidiControlsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  /// CC [number] at [value] on channel 1.
  Future<void> receive(WidgetTester tester, int number, int value) async {
    messages.add(
      MidiInputMessage(
        const MidiInputSession('usb', 1),
        RawControllerInput(
          kind: ControllerSourceKind.midiCc,
          id: number,
          value: value,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
  }

  Future<void> shot(WidgetTester tester, String name) async {
    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(MidiControlsPage),
      matchesGoldenFile('goldens/midi_controls_$name.png'),
    );
  }

  group('native MIDI references', () {
    testWidgets('connected controls', (tester) async {
      await pump(tester, seeded: true);
      await shot(tester, 'connected');
    });
    for (final locale in const [Locale('en'), Locale('es')]) {
      testWidgets("another device's tempo $locale", (tester) async {
        await pump(
          tester,
          seeded: true,
          locale: locale,
          transport: const TransportState(
            tempoBpm: 128.47,
            tempoSource: TempoSource.external,
            clock: ClockStatus(state: ClockState.synced, bpm: 124),
          ),
          midiSync: const MidiSyncSettings(
            source: (id: 'drums', name: 'Drum machine'),
          ),
        );
        await tester.ensureVisible(find.byKey(const Key('midi_open_sync')));
        await tester.pumpAndSettle();
        await shot(tester, 'clock_source_${locale.languageCode}');
      }, skip: !rendersScreenshots);
    }
    // Appearance › Setup opens as › Sheet: the page at full size in the
    // sheet, its body scrolling.
    testWidgets('in the Setup sheet', (tester) async {
      await pump(tester, seeded: true, sheet: true);
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/settings_sheet_midi.png'),
      );
    }, skip: !rendersScreenshots);

    testWidgets('continuous range editor', (tester) async {
      await pump(tester, seeded: true);
      await tap(tester, 'midi_row_edit_m1');
      await shot(tester, 'continuous');
    });
    testWidgets('activation and parameter button', (tester) async {
      final target = const FxChainTarget(FxAddress(stage: FxStage.track))
          .canonicalString();
      await pump(
        tester,
        savedMapping: MidiMapping(
          id: 'm1',
          source: _source,
          behavior: MidiBehavior.momentary,
          controls: [
            MidiParameterControl(key: target, low: 0, high: 1),
            MidiParameterControl(
              key: const TrackVolumeTarget(0).canonicalString(),
              low: 0.3,
              high: 0.8,
            ),
          ],
        ),
      );
      await tap(tester, 'midi_row_edit_m1');
      await shot(tester, 'momentary');
    });
    testWidgets('Mixer gain mappings use physical units', (tester) async {
      when(() => looper.state).thenReturn(
        LooperState(
          tracks: [for (var i = 0; i < 8; i++) Track(channel: i)],
          status: const EngineStatus(
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
          ),
          outputBusCount: 1,
        ),
      );
      await pump(
        tester,
        savedMapping: MidiMapping(
          id: 'm1',
          source: _source,
          behavior: MidiBehavior.continuous,
          controls: [
            for (final target in const [
              TrackVolumeTarget(0),
              LaneVolumeTarget(1, 0),
              MonitorVolumeTarget(0),
            ])
              MidiParameterControl(
                key: target.canonicalString(),
                low: 0.5,
                high: 1,
              ),
          ],
        ),
      );
      await tap(tester, 'midi_row_edit_m1');
      await shot(tester, 'mixer_gains');
    });
    testWidgets('Mixer pan and output mappings use physical units', (
      tester,
    ) async {
      when(() => looper.state).thenReturn(
        LooperState(
          tracks: [for (var i = 0; i < 8; i++) Track(channel: i)],
          status: const EngineStatus(sampleRate: 48000, outputChannels: 2),
          outputBusCount: 1,
        ),
      );
      await pump(
        tester,
        savedMapping: MidiMapping(
          id: 'm1',
          source: _source,
          behavior: MidiBehavior.continuous,
          controls: [
            for (final target in const [
              TrackPanTarget(0),
              OutputBalanceTarget(0),
              OutputLevelTarget(0),
            ])
              MidiParameterControl(
                key: target.canonicalString(),
                low: 0.5,
                high: 1,
              ),
          ],
        ),
      );
      await tap(tester, 'midi_row_edit_m1');
      await shot(tester, 'mixer_placement');
    });
    testWidgets('Click range reads 100 to 200 percent of unity', (
      tester,
    ) async {
      const target = ClickVolumeTarget();
      await pump(
        tester,
        savedMapping: MidiMapping(
          id: 'm1',
          source: _source,
          behavior: MidiBehavior.continuous,
          controls: [
            MidiParameterControl(
              key: target.canonicalString(),
              low: 0.5,
              high: 1,
            ),
          ],
        ),
      );
      await tap(tester, 'midi_row_edit_m1');
      expect(find.text('LO 100%'), findsOneWidget);
      expect(find.text('HI 200%'), findsOneWidget);
      await shot(tester, 'click_range');
    });
    testWidgets('Playback range offers Loop and Once endpoints', (
      tester,
    ) async {
      const target = DefaultOneShotTarget();
      await pump(
        tester,
        oneShotSnapshot: OneShotSnapshot(
          defaultOneShot: false,
          trackOverrides: const {},
        ),
        savedMapping: MidiMapping(
          id: 'm1',
          source: _source,
          behavior: MidiBehavior.continuous,
          controls: [
            MidiParameterControl(
              key: target.canonicalString(),
              low: 0,
              high: 1,
            ),
          ],
        ),
      );
      await tap(tester, 'midi_row_edit_m1');
      await tap(tester, 'midi_control_${target.canonicalString()}');
      expect(find.text('Loop'), findsWidgets);
      expect(find.text('Once'), findsWidgets);
      await shot(tester, 'playback_range');
    });
    testWidgets('Outputs offers one Click destination', (tester) async {
      await pump(tester, seeded: true);
      await tap(tester, 'midi_row_edit_m1');
      await tap(tester, 'midi_add_control');
      await tap(tester, 'expression_kind_output');
      expect(
        find.byKey(const Key('expression_destination_click')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('expression_destination_output:0')),
        findsNothing,
      );
      await shot(tester, 'click_destination');
    });
    testWidgets('Decay endpoints distinguish default and fixed Track 8', (
      tester,
    ) async {
      await pump(
        tester,
        savedMapping: MidiMapping(
          id: 'm1',
          source: _source,
          behavior: MidiBehavior.continuous,
          controls: [
            for (final target in const [
              DefaultDecayTarget(),
              TrackDecayTarget(7),
            ])
              MidiParameterControl(
                key: target.canonicalString(),
                low: 0,
                high: 1,
              ),
          ],
        ),
      );
      await tap(tester, 'midi_row_edit_m1');
      expect(find.text('LO Off · Keep layers'), findsNWidgets(2));
      expect(find.text('HI 100%'), findsNWidgets(2));
      await shot(tester, 'decay_ranges');
    });
    testWidgets('Record length range reads Auto to 64 bars', (tester) async {
      const target = DefaultRecordLengthTarget();
      await pump(
        tester,
        savedMapping: MidiMapping(
          id: 'm1',
          source: _source,
          behavior: MidiBehavior.continuous,
          controls: [
            MidiParameterControl(
              key: target.canonicalString(),
              low: 0,
              high: 1,
            ),
          ],
        ),
      );
      await tap(tester, 'midi_row_edit_m1');
      final key = target.canonicalString();
      await tap(tester, 'midi_control_$key');
      expect(find.byKey(Key('midi_range_low_$key')), findsOneWidget);
      expect(find.text('Auto'), findsWidgets);
      expect(find.text('64 bars'), findsWidgets);
      await shot(tester, 'record_length_range');
    });
    testWidgets('Record timing range names both musical choices', (
      tester,
    ) async {
      const target = DefaultRecordTimingTarget();
      await pump(
        tester,
        savedMapping: MidiMapping(
          id: 'm1',
          source: _source,
          behavior: MidiBehavior.continuous,
          controls: [
            MidiParameterControl(
              key: target.canonicalString(),
              low: 0,
              high: 1,
            ),
          ],
        ),
      );
      expect(timing.state.recordTimingReady, isTrue);
      await tap(tester, 'midi_row_edit_m1');
      final key = target.canonicalString();
      await tap(tester, 'midi_control_$key');
      expect(find.byKey(Key('midi_range_low_$key')), findsOneWidget);
      expect(find.text('Immediately'), findsWidgets);
      expect(find.text('1/16 note'), findsWidgets);
      await shot(tester, 'record_timing_range');
    });
    testWidgets('Count-in MIDI named endpoints at console size', (
      tester,
    ) async {
      const target = CountInValueTarget();
      await pump(
        tester,
        recordStartSnapshot: RecordStartSnapshot(
          settings: RecordStartSettings(countInBars: 2, soundStart: false),
          captureLocked: false,
        ),
        savedMapping: MidiMapping(
          id: 'm1',
          source: _source,
          behavior: MidiBehavior.continuous,
          controls: [
            MidiParameterControl(
              key: target.canonicalString(),
              low: 0,
              high: 1,
            ),
          ],
        ),
      );
      await tap(tester, 'midi_row_edit_m1');
      await tap(tester, 'midi_control_${target.canonicalString()}');
      expect(find.text('4 bars'), findsWidgets);
      expect(find.text('Off'), findsWidgets);
      await shot(tester, 'count_in_range');
    });
    testWidgets('Loop controls offers the default decay', (tester) async {
      await pump(tester, seeded: true);
      await tap(tester, 'midi_row_edit_m1');
      await tap(tester, 'midi_add_control');
      await tap(tester, 'expression_kind_loopControls');
      expect(
        find.byKey(const Key('expression_destination_loop:defaults')),
        findsOneWidget,
      );
      await shot(tester, 'decay_destination');
    });
    testWidgets('message formats', (tester) async {
      await pump(tester);
      await tap(tester, 'midi_add_mapping');
      await tap(tester, 'explain_Message format');
      await tester.pump(const Duration(milliseconds: 400));
      // The bubble stands over the page.
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/midi_controls_format_explained.png'),
      );
      await tester.tapAt(const Offset(960, 20));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tap(tester, 'midi_format');
      await shot(tester, 'formats');
    });
    testWidgets('waiting for the first control', (tester) async {
      await pump(tester);
      await tap(tester, 'midi_add_mapping');
      await shot(tester, 'listening');
    });
    // The ExternalMidiLearn board: a saved mapping that listens again, with
    // the last messages and the clock coming in.
    for (final locale in const [Locale('en'), Locale('es')]) {
      testWidgets('the board, ${locale.languageCode}', (tester) async {
        await pump(
          tester,
          locale: locale,
          savedMapping: _boardMapping(),
          transport: const TransportState(
            tempoBpm: 84,
            tempoSource: TempoSource.external,
          ),
        );
        await tap(tester, 'midi_row_edit_m1');
        await tap(tester, 'midi_kind_midiCc');
        for (final value in [74, 81, 88]) {
          await receive(tester, 22, value);
        }
        await tap(tester, 'midi_learn');
        await shot(tester, 'board_${locale.languageCode}');
      });
      testWidgets('learned, ${locale.languageCode}', (tester) async {
        await pump(tester, locale: locale, savedMapping: _boardMapping());
        await tap(tester, 'midi_row_edit_m1');
        await tap(tester, 'midi_learn');
        await receive(tester, 22, 88);
        await tester.pumpAndSettle();
        await shot(tester, 'learned_${locale.languageCode}');
      });
      testWidgets('a full editor, ${locale.languageCode}', (tester) async {
        await pump(
          tester,
          locale: locale,
          savedMapping: _fullMapping(),
          extra: _boardMapping(),
        );
        await tap(tester, 'midi_row_edit_full');
        await tap(tester, 'midi_channel_all');
        await tap(tester, 'midi_learn');
        await receive(tester, 22, 88);
        await tester.pumpAndSettle();
        await tap(tester, 'midi_knob_false');
        await tap(tester, 'midi_channel');
        await tap(tester, 'midi_channel_15');
        await tap(tester, 'midi_channel');
        await tap(tester, 'midi_channel_0');
        store.refuse = true;
        await shot(tester, 'full_${locale.languageCode}');
      });
      testWidgets('one destination, ${locale.languageCode}', (tester) async {
        await pump(tester, locale: locale, seeded: true);
        await tap(tester, 'midi_row_edit_m1');
        await tap(
          tester,
          'midi_control_${const TrackVolumeTarget(0).canonicalString()}',
        );
        await shot(tester, 'destination_${locale.languageCode}');
      });
      testWidgets('Hear click ends, ${locale.languageCode}', (tester) async {
        final key = const ClickModeValueTarget().canonicalString();
        await pump(
          tester,
          clickModeSnapshot: const ClickModeSnapshot(
            mode: ClickMode.off,
            captureLocked: false,
          ),
          locale: locale,
          savedMapping: MidiMapping(
            id: 'm1',
            source: _source,
            behavior: MidiBehavior.momentary,
            controls: [MidiParameterControl(key: key, low: 0, high: 1)],
          ),
        );
        await tap(tester, 'midi_row_edit_m1');
        await tap(tester, 'midi_control_$key');
        await shot(tester, 'click_ends_${locale.languageCode}');
      });
    }
    testWidgets('channels', (tester) async {
      await pump(tester, seeded: true);
      await tap(tester, 'midi_row_edit_m1');
      await tap(tester, 'midi_channel');
      await shot(tester, 'channels');
    });
    for (final (suffix, locale) in [('', null), ('_es', const Locale('es'))]) {
      testWidgets('unavailable target stays repairable$suffix', (tester) async {
        await pump(
          tester,
          locale: locale,
          savedMapping: MidiMapping(
            id: 'm1',
            source: _source,
            behavior: MidiBehavior.continuous,
            controls: [
              MidiParameterControl(
                key: const FxParamTarget(
                  address: FxAddress(stage: FxStage.track),
                  slotId: 'missing-delay',
                  param: 0,
                ).canonicalString(),
                low: 0.2,
                high: 0.7,
              ),
            ],
          ),
        );
        await shot(tester, 'missing_row$suffix');
        await tap(tester, 'midi_row_edit_m1');
        await shot(tester, 'missing$suffix');
      });
      testWidgets('one of two effects removed$suffix', (tester) async {
        await pump(
          tester,
          locale: locale,
          savedMapping: MidiMapping(
            id: 'm1',
            source: _source,
            behavior: MidiBehavior.continuous,
            controls: [
              MidiParameterControl(
                key: const TrackVolumeTarget(1).canonicalString(),
                low: 0,
                high: 0.5,
              ),
              MidiParameterControl(
                key: const FxParamTarget(
                  address: FxAddress(stage: FxStage.track),
                  slotId: 'missing-delay',
                  param: 0,
                ).canonicalString(),
                low: 0.2,
                high: 0.7,
              ),
            ],
          ),
        );
        await shot(tester, 'missing_one_row$suffix');
        await tap(tester, 'midi_row_edit_m1');
        await shot(tester, 'missing_one$suffix');
      });
    }
    testWidgets('failed off stays paused with recovery choices', (
      tester,
    ) async {
      await pump(tester, seeded: true);
      store.refuse = true;
      await tap(tester, 'midi_listen_off');
      expect(control.state.midiRemotePaused, isTrue);
      expect(find.byKey(const Key('midi_listen_notice')), findsOneWidget);
      expect(find.byKey(const Key('midi_storage_notice')), findsOneWidget);
      await shot(tester, 'paused');
    });
    testWidgets('damaged configuration remains recoverable', (tester) async {
      await pump(tester, malformed: true);
      await shot(tester, 'unavailable');
    });
    testWidgets('disconnection retains saved assignments', (tester) async {
      await pump(tester, seeded: true);
      const gone = MidiConnection(
        selectedId: 'usb',
        selectedName: 'USB controller',
      );
      when(() => devices.connection).thenReturn(gone);
      connections.add(gone);
      await tester.pump();
      await tester.pumpAndSettle();
      await shot(tester, 'disconnected');
    });
  }, skip: !rendersScreenshots);
}
