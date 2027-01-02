import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:controller_repository/controller_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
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
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/midi_controls/midi_controls_page.dart';
import 'package:segno/control/view/pedal_setup/external_control_target_list.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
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
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/fake_audio_engine.dart';
import '../helpers/mock_click_tempo_settings.dart';
import '../helpers/mock_decay_playback_settings.dart';
import '../helpers/mock_midi_sync.dart';
import '../helpers/row_edges.dart';
import '../helpers/standard_palettes.dart';
import '../helpers/test_fade_settings.dart';
import '../helpers/test_log.dart';
import '../helpers/test_mix_settings.dart';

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

const _connection = MidiConnection(
  devices: [MidiDevice(id: 'usb', name: 'USB controller')],
  open: {'usb'},
  selectedId: 'usb',
  selectedName: 'USB controller',
);

void main() {
  late _MockLooper looper;
  late _MockMidiDevices devices;
  late StreamController<LooperState> looperStates;
  late StreamController<MidiConnection> connections;
  late StreamController<MidiInputMessage> messages;
  late _Store store;
  late ControlCubit control;
  late MockClickTempoSettings tempo;
  late RecordSettings record;
  late RecordTimingCubit timing;
  late RecordTiming confirmedTiming;
  late GridDivision rememberedDivision;
  var captureMicros = 0;

  setUp(() {
    captureMicros = 0;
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
    when(() => looper.mixGeneration).thenReturn(0);
    when(() => looper.mixSettingsSettled).thenReturn(true);
    when(() => looper.mixRecoveryRequired).thenReturn(false);
    when(() => looper.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => looper.mixSettingsSnapshot).thenReturn(MixSettingsSnapshot());
    when(() => looper.laneCount(any())).thenReturn(1);
    when(() => looper.inputSetup).thenReturn(const InputSetup.empty());
    when(() => looper.trackEffects(any())).thenReturn(const []);
    when(() => looper.laneEffects(any(), any())).thenReturn(const []);
    when(() => looper.monitorEffects(any())).thenReturn(const []);
    when(() => looper.outputEffects(any())).thenReturn(const []);
    when(() => looper.allTrackChains()).thenReturn(const {});
    when(() => looper.allMonitors()).thenReturn(const {});
    when(() => looper.allLaneChains()).thenReturn(const {});
    when(() => looper.allTracksEffects).thenReturn(const []);
    when(() => looper.allTracksChainEnabled).thenReturn(true);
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
    registerFallbackValue(RecordStartEditKind.countIn);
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
    double? clickVolume = 1,
    ClickModeSnapshot? clickModeSnapshot,
    RecordStartSnapshot? recordStartSnapshot,
    DecaySnapshot? decaySnapshot,
    OneShotSnapshot? oneShotSnapshot,
    RecordTiming currentTiming = RecordTiming.immediately,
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
    confirmedTiming = currentTiming;
    rememberedDivision = currentTiming.division;
    await settings.restoreRecordTimingCheckpoint((
      quantize: currentTiming.quantize,
      division: rememberedDivision.code,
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
        decay: playback,
        oneShot: playback,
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
      initialState: const LooperState(),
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
            BlocProvider.value(value: mockMidiSync()),
            BlocProvider<LooperBloc>.value(value: looperBloc),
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
            navigatorKey: routeEntry ? segnoNavigatorKey : null,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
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
                : const MidiControlsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final target = find.byKey(Key(key));
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> receive(
    WidgetTester tester,
    ControllerSourceKind kind,
    int number,
    int value, {
    int channel = 0,
    MidiInputSession session = const MidiInputSession('usb', 1),
  }) async {
    messages.add(
      MidiInputMessage(
        session,
        RawControllerInput(
          kind: kind,
          id: number,
          value: value,
          midiChannel: channel,
        ),
        timestampMicros: captureMicros += 1000,
      ),
    );
    // Capture time, not wall-clock test speed, defines compound freshness.
    await tester.pump(const Duration(milliseconds: 1));
  }

  Future<void> pickTrackVolume(WidgetTester tester, int channel) async {
    await tap(tester, 'expression_kind_recordedTrack');
    await tap(tester, 'expression_destination_track:$channel');
    await tap(
      tester,
      'external_pick_${externalControlKey(TrackVolumeTarget(channel))}',
    );
  }

  testWidgets('Click maps from Outputs with full range and no Save preview', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_add_control');
    await tap(tester, 'expression_kind_output');
    await tap(tester, 'expression_destination_click');
    await tap(
      tester,
      'external_pick_${externalControlKey(const ClickVolumeTarget())}',
    );
    final clickKey = const ClickVolumeTarget().canonicalString();
    await tap(tester, 'midi_control_$clickKey');
    expect(find.byKey(Key('midi_range_low_$clickKey')), findsOneWidget);
    expect(find.byKey(Key('midi_range_high_$clickKey')), findsOneWidget);
    await tap(tester, 'setup_leading');
    await tap(tester, 'midi_save');
    final click = control.state.midiMappings
        .byId('m1')!
        .controls
        .whereType<MidiParameterControl>()
        .singleWhere((control) => control.key == clickKey);
    expect((click.low, click.high), (0, 1));
    verifyNever(() => looper.setClickVolume(any()));
  });

  testWidgets('Decay maps from Loop controls with full range and no preview', (
    tester,
  ) async {
    await pump(
      tester,
      seeded: true,
      decaySnapshot: DecaySnapshot(
        defaultPercent: 50,
        trackOverrides: const {},
      ),
    );
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_add_control');
    await tap(tester, 'expression_kind_loopControls');
    await tap(tester, 'expression_destination_loop:defaults');
    await tap(
      tester,
      'external_pick_${externalControlKey(const DefaultDecayTarget())}',
    );
    final key = const DefaultDecayTarget().canonicalString();
    await tap(tester, 'midi_control_$key');
    expect(find.byKey(Key('midi_range_low_$key')), findsOneWidget);
    await tap(tester, 'setup_leading');
    await tap(tester, 'midi_save');
    final saved = control.state.midiMappings
        .byId('m1')!
        .controls
        .whereType<MidiParameterControl>()
        .singleWhere((control) => control.key == key);
    expect((saved.low, saved.high), (0, 1));
    verifyNever(() => looper.setOverdubDecay(any()));
  });

  testWidgets('Hear click maps named Off to Always without Save audio', (
    tester,
  ) async {
    await pump(
      tester,
      seeded: true,
      clickModeSnapshot: const ClickModeSnapshot(
        mode: ClickMode.off,
        captureLocked: false,
      ),
    );
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_add_control');
    await tap(tester, 'expression_kind_loopControls');
    await tap(tester, 'expression_destination_loop:defaults');
    await tap(
      tester,
      'external_pick_${externalControlKey(const ClickModeValueTarget())}',
    );
    final key = const ClickModeValueTarget().canonicalString();
    await tap(tester, 'midi_control_$key');
    final low = find.byKey(Key('midi_range_low_$key'));
    final high = find.byKey(Key('midi_range_high_$key'));
    expect(
      find.descendant(of: low, matching: find.text('Off')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: high, matching: find.text('Always')),
      findsOneWidget,
    );
    await tap(tester, 'setup_leading');
    await tap(tester, 'midi_save');
    final saved = control.state.midiMappings
        .byId('m1')!
        .controls
        .whereType<MidiParameterControl>()
        .singleWhere((control) => control.key == key);
    expect((saved.low, saved.high), (0, 1));
    verifyNever(() => tempo.setClickMode(ClickMode.off));
    verifyNever(() => looper.setClickMode(ClickMode.off));
  });

  testWidgets('Hear click MIDI repair Escape preserves raw range', (
    tester,
  ) async {
    final oldKey = const TrackVolumeTarget(0).canonicalString();
    final original = MidiMapping(
      id: 'm1',
      source: _source,
      behavior: MidiBehavior.continuous,
      controls: [MidiParameterControl(key: oldKey, low: 0.2, high: 0.8)],
    );
    await pump(
      tester,
      savedMapping: original,
      clickModeSnapshot: const ClickModeSnapshot(
        mode: ClickMode.recFirst,
        captureLocked: false,
      ),
    );
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_control_$oldKey');
    await tap(tester, 'midi_control_change_$oldKey');
    await tap(tester, 'expression_kind_loopControls');
    await tap(tester, 'expression_destination_loop:defaults');
    await tap(
      tester,
      'external_pick_${externalControlKey(const ClickModeValueTarget())}',
    );
    final key = const ClickModeValueTarget().canonicalString();
    await tap(tester, 'midi_control_$key');
    await tap(tester, 'midi_low_${key}_playRec');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tap(tester, 'setup_leading');
    await tap(tester, 'midi_save');
    final repaired =
        control.state.midiMappings.byId('m1')!.controls.single
            as MidiParameterControl;
    expect(repaired.key, key);
    expect((repaired.low, repaired.high), (0.2, 0.8));
  });

  testWidgets('Count-in MIDI uses named Off to four-bar endpoints', (
    tester,
  ) async {
    await pump(
      tester,
      seeded: true,
      recordStartSnapshot: RecordStartSnapshot(
        settings: RecordStartSettings(countInBars: 0, soundStart: true),
        captureLocked: false,
      ),
    );
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_add_control');
    await tap(tester, 'expression_kind_loopControls');
    await tap(tester, 'expression_destination_loop:defaults');
    await tap(
      tester,
      'external_pick_${externalControlKey(const CountInValueTarget())}',
    );
    final key = const CountInValueTarget().canonicalString();
    await tap(tester, 'midi_control_$key');
    final low = find.byKey(Key('midi_range_low_$key'));
    final high = find.byKey(Key('midi_range_high_$key'));
    expect(
      find.descendant(of: low, matching: find.text('Off')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: high, matching: find.text('4 bars')),
      findsOneWidget,
    );
    await tap(tester, 'setup_leading');
    await tap(tester, 'midi_save');
    final saved = control.state.midiMappings
        .byId('m1')!
        .controls
        .whereType<MidiParameterControl>()
        .singleWhere((control) => control.key == key);
    expect((saved.low, saved.high), (0, 1));
    verifyNever(
      () => looper.setRecordStartSettings(
        countInBars: any(named: 'countInBars'),
        soundStart: any(named: 'soundStart'),
        editKind: any(named: 'editKind'),
        releasedSettings: any(named: 'releasedSettings'),
      ),
    );
  });

  testWidgets('Count-in MIDI repair Escape preserves raw range', (
    tester,
  ) async {
    final oldKey = const TrackVolumeTarget(0).canonicalString();
    final original = MidiMapping(
      id: 'm1',
      source: _source,
      behavior: MidiBehavior.continuous,
      controls: [MidiParameterControl(key: oldKey, low: 0.2, high: 0.8)],
    );
    await pump(
      tester,
      savedMapping: original,
      recordStartSnapshot: RecordStartSnapshot(
        settings: RecordStartSettings(countInBars: 1, soundStart: false),
        captureLocked: false,
      ),
    );
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_control_$oldKey');
    await tap(tester, 'midi_control_change_$oldKey');
    await tap(tester, 'expression_kind_loopControls');
    await tap(tester, 'expression_destination_loop:defaults');
    await tap(
      tester,
      'external_pick_${externalControlKey(const CountInValueTarget())}',
    );
    final key = const CountInValueTarget().canonicalString();
    await tap(tester, 'midi_control_$key');
    await tap(tester, 'midi_low_${key}_4');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tap(tester, 'setup_leading');
    await tap(tester, 'midi_save');
    final repaired =
        control.state.midiMappings.byId('m1')!.controls.single
            as MidiParameterControl;
    expect(repaired.key, key);
    expect((repaired.low, repaired.high), (0.2, 0.8));
  });

  testWidgets('Record length keeps Auto to 64 bars as a draft until Save', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    clearInteractions(looper);
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_add_control');
    await tap(tester, 'expression_kind_loopControls');
    await tap(tester, 'expression_destination_loop:defaults');
    await tap(
      tester,
      'external_pick_${externalControlKey(const DefaultRecordLengthTarget())}',
    );
    final key = const DefaultRecordLengthTarget().canonicalString();
    await tap(tester, 'midi_control_$key');
    final low = find.byKey(Key('midi_range_low_$key'));
    final high = find.byKey(Key('midi_range_high_$key'));
    expect(low, findsOneWidget);
    expect(high, findsOneWidget);
    expect(
      find.descendant(of: low, matching: find.text('Auto')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: high, matching: find.text('64 bars')),
      findsOneWidget,
    );
    await tap(tester, 'setup_leading');
    expect(control.state.midiMappings.byId('m1')!.controls, hasLength(1));
    await tap(tester, 'midi_save');
    final saved = control.state.midiMappings
        .byId('m1')!
        .controls
        .whereType<MidiParameterControl>()
        .singleWhere((control) => control.key == key);
    expect((saved.low, saved.high), (0, 1));
    verifyNever(
      () => looper.setLengthSettings(
        defaultBars: any(named: 'defaultBars'),
        overrides: any(named: 'overrides'),
        released: any(named: 'released'),
        mode: any(named: 'mode'),
      ),
    );
  });

  testWidgets('Record timing keeps Immediately to sixteenth draft-only', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    expect(timing.state.recordTimingReady, isTrue);
    clearInteractions(looper);
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_add_control');
    await tap(tester, 'expression_kind_loopControls');
    await tap(tester, 'expression_destination_loop:defaults');
    await tap(
      tester,
      'external_pick_${externalControlKey(const DefaultRecordTimingTarget())}',
    );
    final key = const DefaultRecordTimingTarget().canonicalString();
    await tap(tester, 'midi_control_$key');
    final low = find.byKey(Key('midi_range_low_$key'));
    final high = find.byKey(Key('midi_range_high_$key'));
    expect(low, findsOneWidget);
    expect(high, findsOneWidget);
    expect(
      find.descendant(of: low, matching: find.text('Immediately')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: high, matching: find.text('1/16 note')),
      findsOneWidget,
    );
    await tap(tester, 'setup_leading');
    expect(control.state.midiMappings.byId('m1')!.controls, hasLength(1));
    await tap(tester, 'midi_save');
    final saved = control.state.midiMappings
        .byId('m1')!
        .controls
        .whereType<MidiParameterControl>()
        .singleWhere((control) => control.key == key);
    expect((saved.low, saved.high), (0, 1));
    verifyNever(
      () => looper.setRecordTimingSettings(
        defaultTiming: any(named: 'defaultTiming'),
        rememberedDivision: any(named: 'rememberedDivision'),
        trackOverrides: any(named: 'trackOverrides'),
        released: any(named: 'released'),
        editMask: any(named: 'editMask'),
      ),
    );
  });

  testWidgets('Loop/Once range edits are draft-only and Escape restores low', (
    tester,
  ) async {
    await pump(
      tester,
      seeded: true,
      oneShotSnapshot: OneShotSnapshot(
        defaultOneShot: false,
        trackOverrides: const {},
      ),
    );
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_add_control');
    await tap(tester, 'expression_kind_loopControls');
    await tap(tester, 'expression_destination_loop:defaults');
    await tap(
      tester,
      'external_pick_${externalControlKey(const DefaultOneShotTarget())}',
    );
    final key = const DefaultOneShotTarget().canonicalString();
    await tap(tester, 'midi_control_$key');
    expect(find.byKey(Key('midi_range_low_$key')), findsOneWidget);
    expect(find.byKey(Key('midi_range_high_$key')), findsOneWidget);
    await tap(tester, 'midi_low_${key}_once');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<SetupOption>(find.byKey(Key('midi_low_${key}_loop')))
          .selected,
      isTrue,
    );
    await tap(tester, 'midi_low_${key}_once');
    await tap(tester, 'setup_leading');
    expect(control.state.midiMappings.byId('m1')!.controls, hasLength(1));
    await tap(tester, 'midi_save');
    final saved = control.state.midiMappings
        .byId('m1')!
        .controls
        .whereType<MidiParameterControl>()
        .singleWhere((control) => control.key == key);
    expect((saved.low, saved.high), (1, 1));
    verifyNever(
      () => looper.setOneShotSnapshot(
        defaultOneShot: any(named: 'defaultOneShot'),
        trackOverrides: any(named: 'trackOverrides'),
        released: any(named: 'released'),
      ),
    );
  });

  testWidgets('unavailable Click row can be repaired without changing range', (
    tester,
  ) async {
    final clickKey = const ClickVolumeTarget().canonicalString();
    final original = MidiMapping(
      id: 'm1',
      source: _source,
      behavior: MidiBehavior.continuous,
      controls: [MidiParameterControl(key: clickKey, low: 0.8, high: 0.2)],
    );
    await pump(tester, savedMapping: original, clickVolume: null);
    expect(find.byKey(const Key('midi_row_warning_m1')), findsOneWidget);
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_control_$clickKey');
    await tap(tester, 'midi_control_change_$clickKey');
    await pickTrackVolume(tester, 2);
    expect(control.state.midiMappings.byId('m1'), original);
    await tap(tester, 'midi_save');
    final repaired =
        control.state.midiMappings.byId('m1')!.controls.single
            as MidiParameterControl;
    expect(repaired.key, const TrackVolumeTarget(2).canonicalString());
    expect((repaired.low, repaired.high), (0.8, 0.2));
  });

  testWidgets('unavailable Loop/Once row repairs a reversed authored range', (
    tester,
  ) async {
    final oldKey = const DefaultOneShotTarget().canonicalString();
    final original = MidiMapping(
      id: 'm1',
      source: _source,
      behavior: MidiBehavior.continuous,
      controls: [MidiParameterControl(key: oldKey, low: 1, high: 0)],
    );
    await pump(tester, savedMapping: original);
    expect(find.byKey(const Key('midi_row_warning_m1')), findsOneWidget);
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_control_$oldKey');
    await tap(tester, 'midi_control_change_$oldKey');
    await pickTrackVolume(tester, 2);
    expect(control.state.midiMappings.byId('m1'), original);
    await tap(tester, 'midi_save');
    final repaired =
        control.state.midiMappings.byId('m1')!.controls.single
            as MidiParameterControl;
    expect(repaired.key, const TrackVolumeTarget(2).canonicalString());
    // A literal 1.0 on a level fader is unity (decision 46).
    expect(
      (repaired.low, repaired.high),
      (const TrackVolumeTarget(2).mappingTop, 0),
    );
  });

  testWidgets('Learn a control opens the editor listening for anything', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, 'midi_add_mapping');
    final learn = control.state.midiEdit!.learn!;
    expect(learn.isListening, isTrue);
    expect(learn.protocol, MidiProtocol.standard);
    expect((learn.kind, learn.channel), (null, null));
    expect(_chosen(tester, 'midi_kind_any'), isTrue);
    expect(_chosen(tester, 'midi_channel_all'), isTrue);
  });

  testWidgets('Note and a channel narrow what Learn hears', (tester) async {
    await pump(tester);
    await tap(tester, 'midi_add_mapping');
    await tap(tester, 'midi_kind_midiNote');
    // Learn goes on when the channel page closes, chosen or not.
    await tap(tester, 'midi_channel');
    expect(control.state.midiEdit!.learn, isNull);
    await tap(tester, 'setup_leading');
    expect(control.state.midiEdit!.learn!.isListening, isTrue);
    await tap(tester, 'midi_channel');
    await tap(tester, 'midi_channel_3');
    await receive(tester, ControllerSourceKind.midiCc, 22, 64, channel: 3);
    await receive(tester, ControllerSourceKind.midiNote, 60, 90, channel: 2);
    expect(control.state.midiEdit!.learn!.isListening, isTrue);
    await receive(tester, ControllerSourceKind.midiNote, 61, 90, channel: 3);
    await tester.pumpAndSettle();
    expect(find.textContaining('channel 4'), findsOneWidget);
  });

  testWidgets('Coming in lists the last four messages, newest first', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    await tap(tester, 'midi_row_edit_m1');
    expect(find.byKey(const Key('midi_incoming_empty')), findsOneWidget);
    for (final value in [10, 20, 30, 40, 50]) {
      await receive(tester, ControllerSourceKind.midiCc, 21, value);
    }
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('midi_incoming_empty')), findsNothing);
    expect(find.text('10'), findsNothing);
    final tops = [
      for (final value in [50, 40, 30, 20])
        tester.getTopLeft(find.text('$value')).dy,
    ];
    expect(tops, [...tops]..sort());
  });

  testWidgets('failed same-value Save keeps editor draft and warning', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    await tester.tap(find.byKey(const Key('midi_row_edit_m1')));
    await tester.pumpAndSettle();
    store.refuse = true;
    await tester.tap(find.byKey(const Key('midi_save')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('midi_source_name')), findsOneWidget);
    expect(find.byKey(const Key('midi_editor_notice')), findsOneWidget);
    expect(control.state.midiMappings.byId('m1'), _mapping());
  });

  for (final scenario in [
    (
      name: 'CC',
      protocol: MidiProtocol.standard,
      kind: ControllerSourceKind.midiCc,
      number: 23,
      parameter: null,
      bank: null,
      prefix: <(int, int)>[],
      value: 64,
    ),
    (
      name: 'Note',
      protocol: MidiProtocol.standard,
      kind: ControllerSourceKind.midiNote,
      number: 60,
      parameter: null,
      bank: null,
      prefix: <(int, int)>[],
      value: 100,
    ),
    (
      name: 'Program',
      protocol: MidiProtocol.standard,
      kind: ControllerSourceKind.midiProgram,
      number: 12,
      parameter: null,
      bank: null,
      prefix: <(int, int)>[],
      value: 0,
    ),
    (
      name: '14-bit CC',
      protocol: MidiProtocol.cc14,
      kind: ControllerSourceKind.midiCc,
      number: 1,
      parameter: null,
      bank: null,
      prefix: [(1, 64)],
      value: 7,
    ),
    (
      name: 'NRPN',
      protocol: MidiProtocol.nrpn,
      kind: ControllerSourceKind.midiCc,
      number: 6,
      parameter: 130,
      bank: null,
      prefix: [(99, 1), (98, 2), (6, 64)],
      value: 7,
    ),
    (
      name: 'Bank Program',
      protocol: MidiProtocol.bankProgram,
      kind: ControllerSourceKind.midiProgram,
      number: 12,
      parameter: null,
      bank: 130,
      prefix: [(0, 1), (32, 2)],
      value: 0,
    ),
    (
      name: 'Relative CC',
      protocol: MidiProtocol.relative,
      kind: ControllerSourceKind.midiCc,
      number: 23,
      parameter: null,
      bank: null,
      prefix: <(int, int)>[],
      value: 65,
    ),
  ]) {
    testWidgets('${scenario.name} learns, chooses a target and saves', (
      tester,
    ) async {
      await pump(tester);
      await tap(tester, 'midi_add_mapping');
      if (scenario.protocol != MidiProtocol.standard) {
        await tap(tester, 'midi_format');
        await tap(tester, 'midi_format_${scenario.protocol.name}');
      }
      expect(find.byKey(const Key('midi_listening')), findsOneWidget);
      for (final (number, value) in scenario.prefix) {
        await receive(
          tester,
          ControllerSourceKind.midiCc,
          number,
          value,
          channel: 3,
        );
      }
      await receive(
        tester,
        scenario.kind,
        switch (scenario.protocol) {
          MidiProtocol.cc14 => 33,
          MidiProtocol.nrpn => 38,
          _ => scenario.number,
        },
        scenario.value,
        channel: 3,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('midi_listening')), findsNothing);
      expect(
        find.byKey(const Key('midi_received')),
        scenario.protocol == MidiProtocol.standard
            ? findsNothing
            : findsOneWidget,
      );
      expect(control.state.midiMappings.mappings, isEmpty);
      await tap(tester, 'midi_add_control');
      await pickTrackVolume(tester, 2);
      await tap(tester, 'midi_save');
      final saved = control.state.midiMappings.mappings.single;
      expect(
        saved.source,
        MidiSource(
          device: 'usb',
          kind: scenario.kind,
          number: scenario.number,
          channel: 3,
          protocol: scenario.protocol,
          parameter: scenario.parameter,
          bank: scenario.bank,
        ),
      );
      // A new level mapping tops out at unity gain (0 dB), not +6 dB.
      const target = TrackVolumeTarget(2);
      expect(
        saved.controls.single,
        MidiParameterControl(
          key: target.canonicalString(),
          low: 0,
          high: target.mappingTop,
        ),
      );
      final top = (saved.controls.single as MidiParameterControl).high;
      expect(target.toDomain(top), closeTo(1.0, 1e-9));
      final persisted = jsonDecode(
        (await store.getString('midi.configuration'))!,
      ) as Map<String, dynamic>;
      expect(persisted['mappings'], [saved.toJson()]);
      expect(control.state.midiEdit, isNull);
      expect(find.byKey(Key('midi_row_edit_${saved.id}')), findsOneWidget);
    });
  }

  testWidgets('Cancel discards a learned source and multiple targets', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, 'midi_add_mapping');
    await receive(tester, ControllerSourceKind.midiCc, 23, 64);
    await tap(tester, 'midi_add_control');
    await pickTrackVolume(tester, 0);
    await tap(tester, 'midi_add_control');
    await pickTrackVolume(tester, 1);
    for (final channel in [0, 1]) {
      final key = TrackVolumeTarget(channel).canonicalString();
      expect(find.byKey(Key('midi_control_$key')), findsOneWidget);
    }
    await tap(tester, 'midi_cancel');
    expect(control.state.midiMappings.mappings, isEmpty);
    expect(control.state.midiEdit, isNull);
    expect(await store.getString('midi.configuration'), isNull);
  });

  testWidgets('channel edits can be cancelled then saved as All or exact', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_channel');
    await tap(tester, 'midi_channel_omni');
    expect(control.state.midiMappings.byId('m1')!.source.channel, 0);
    await tap(tester, 'midi_cancel');
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_channel_all');
    await tap(tester, 'midi_save');
    expect(control.state.midiMappings.byId('m1')!.source.channel, isNull);
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_channel');
    await tap(tester, 'midi_channel_15');
    await tap(tester, 'midi_save');
    expect(control.state.midiMappings.byId('m1')!.source.channel, 15);
  });

  testWidgets('disabled source stays reserved and opens its existing mapping', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    await tap(tester, 'midi_row_enable_m1');
    expect(control.state.midiMappings.byId('m1')!.enabled, isFalse);
    await tap(tester, 'midi_add_mapping');
    await receive(tester, ControllerSourceKind.midiCc, 21, 90);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('midi_conflict')), findsOneWidget);
    await tap(tester, 'midi_edit_existing');
    expect(find.byKey(const Key('midi_delete')), findsOneWidget);
    await tap(tester, 'midi_save');
    expect(control.state.midiMappings.mappings, hasLength(1));
    expect(control.state.midiMappings.byId('m1')!.enabled, isFalse);
  });

  testWidgets('failed disable and delete preserve mapping until retry saves', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    final original = await store.getString('midi.configuration');
    store.refuse = true;
    await tap(tester, 'midi_row_enable_m1');
    expect(control.state.midiMappings.byId('m1')!.enabled, isTrue);
    expect(await store.getString('midi.configuration'), original);
    store.refuse = false;
    await tap(tester, 'midi_row_enable_m1');
    expect(control.state.midiMappings.byId('m1')!.enabled, isFalse);
    await tap(tester, 'midi_row_edit_m1');
    store.refuse = true;
    await tap(tester, 'midi_delete');
    expect(control.state.midiMappings.byId('m1'), isNotNull);
    expect(find.byKey(const Key('midi_editor_notice')), findsOneWidget);
    store.refuse = false;
    await tap(tester, 'midi_delete');
    expect(control.state.midiMappings.byId('m1'), isNull);
    expect(find.byKey(const Key('midi_no_mappings')), findsOneWidget);
  });

  testWidgets('Resume On after refused Off keeps confirmed enabled state', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    store.refuse = true;
    await tap(tester, 'midi_listen_off');
    expect(control.state.midiRemotePaused, isTrue);
    store.refuse = false;
    await tap(tester, 'midi_listen_on');
    expect(control.state.midiControlEnabled, isTrue);
    expect(control.state.midiRemotePaused, isFalse);
    expect(control.state.midiMappings.byId('m1'), _mapping());
  });

  testWidgets('Learn ignores stale captures and cancel keeps original source', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_learn');
    await receive(
      tester,
      ControllerSourceKind.midiCc,
      99,
      64,
      session: const MidiInputSession('usb', 0),
    );
    expect(control.state.midiEdit!.learn!.isListening, isTrue);
    await tap(tester, 'midi_learn');
    await receive(tester, ControllerSourceKind.midiCc, 22, 64);
    expect(find.text('CC 21, channel 1'), findsOneWidget);
    await tap(tester, 'midi_save');
    expect(control.state.midiMappings.byId('m1')!.source, _source);
  });

  testWidgets('Learn timeout allows a fresh successful attempt', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, 'midi_add_mapping');
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('midi_listening')), findsNothing);
    expect(find.byKey(const Key('midi_editor_notice')), findsOneWidget);
    await tap(tester, 'midi_learn');
    await receive(tester, ControllerSourceKind.midiNote, 61, 100);
    await tester.pumpAndSettle();
    expect(find.textContaining('channel 1'), findsOneWidget);
    await tap(tester, 'midi_cancel');
    expect(control.state.midiEdit, isNull);
  });

  group('a mapping whose effect was removed', () {
    const gone = FxParamTarget(
      address: FxAddress(stage: FxStage.track),
      slotId: 'drive-1',
      param: 0,
    );
    final goneKey = gone.canonicalString();
    MidiMapping lost({List<MidiControl> others = const []}) => MidiMapping(
      id: 'm1',
      source: _source,
      behavior: MidiBehavior.continuous,
      controls: [
        MidiParameterControl(key: goneKey, low: 0.3, high: 0.7),
        ...others,
      ],
    );
    final repointed = MidiParameterControl(
      key: const TrackVolumeTarget(3).canonicalString(),
      low: 0.3,
      high: 0.7,
    );

    final volume = MidiParameterControl(
      key: const TrackVolumeTarget(1).canonicalString(),
      low: 0,
      high: 0.5,
    );

    testWidgets('says so once and offers another, in place of its switch', (
      tester,
    ) async {
      await pump(tester, savedMapping: lost());
      expect(find.text('Its effect was removed'), findsOneWidget);
      expect(find.textContaining('Missing'), findsNothing);
      expect(find.byKey(const Key('midi_row_enable_m1')), findsNothing);
      expect(find.byKey(const Key('midi_row_meter_m1')), findsNothing);
      expect(find.text('Choose another'), findsOneWidget);
    });

    testWidgets('Choose another keeps the learned control and the range, '
        'on Save', (tester) async {
      await pump(tester, savedMapping: lost());
      await tap(tester, 'midi_row_choose_m1');
      await pickTrackVolume(tester, 3);
      expect(find.byKey(const Key('midi_editor_notice')), findsOneWidget);
      expect(control.state.midiMappings.byId('m1'), lost());
      await tap(tester, 'midi_save');
      final kept = control.state.midiMappings.byId('m1')!;
      expect(kept.source, _source);
      expect(kept.controls, [repointed]);
      expect(find.byKey(const Key('midi_row_choose_m1')), findsNothing);
      expect(find.byKey(const Key('midi_row_enable_m1')), findsOneWidget);
    });

    testWidgets('Back from the chooser returns to the list it opened from', (
      tester,
    ) async {
      await pump(tester, savedMapping: lost());
      await tap(tester, 'midi_row_choose_m1');
      expect(
        find.byKey(const Key('expression_kind_recordedTrack')),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('midi_row_choose_m1')), findsOneWidget);
      expect(control.state.midiEdit, isNull);
      expect(control.state.midiMappings.byId('m1'), lost());
    });

    testWidgets("the editor's row offers another too", (tester) async {
      await pump(tester, savedMapping: lost());
      await tap(tester, 'midi_row_edit_m1');
      expect(find.text('Its effect was removed'), findsOneWidget);
      await tap(tester, 'midi_control_choose_$goneKey');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap(tester, 'midi_control_choose_$goneKey');
      await pickTrackVolume(tester, 3);
      await tap(tester, 'midi_save');
      expect(control.state.midiMappings.byId('m1')!.controls, [repointed]);
    });

    testWidgets('beside a control that still works, keeps the switch', (
      tester,
    ) async {
      await pump(tester, savedMapping: lost(others: [volume]));
      expect(find.text('TRACK 1: its effect was removed'), findsOneWidget);
      expect(find.byKey(const Key('midi_row_enable_m1')), findsOneWidget);
      await tap(tester, 'midi_row_choose_m1');
      await pickTrackVolume(tester, 3);
      await tap(tester, 'midi_save');
      expect(control.state.midiMappings.byId('m1')!.controls, [
        repointed,
        volume,
      ]);
    });

    final chevrons = find.byWidgetPredicate(
      (w) => w is SetupGlyphIcon && w.glyph == SetupGlyph.chevron,
    );

    testWidgets('lines up with a mapping that works, on the list', (
      tester,
    ) async {
      await pump(
        tester,
        savedMapping: lost(),
        extra: MidiMapping(
          id: 'm2',
          source: MidiSource(
            device: 'usb',
            kind: ControllerSourceKind.midiCc,
            number: 22,
            channel: 0,
          ),
          behavior: MidiBehavior.continuous,
          controls: [volume],
        ),
      );
      final removed = rowEdges(
        tester,
        text: find.text('TRACK 1'),
        chevrons: chevrons,
      );
      final works = rowEdges(
        tester,
        text: find.text('TRACK 2 · Volume'),
        chevrons: chevrons,
      );
      expect(removed.text, works.text);
      expect(removed.chevron.left, works.chevron.left);
      final row = tester.getRect(find.byKey(const Key('midi_row_edit_m1')));
      final button = tester.getRect(
        find.byKey(const Key('midi_row_choose_m1')),
      );
      expect(button.center.dy, row.center.dy);
      expect(removed.chevron.center.dy, row.center.dy);
    });

    testWidgets('lines up with a change that works, in the editor', (
      tester,
    ) async {
      await pump(tester, savedMapping: lost(others: [volume]));
      await tester.tap(find.text('CC 21, ch 1'));
      await tester.pumpAndSettle();
      final removed = rowEdges(
        tester,
        text: find.text('TRACK 1'),
        chevrons: chevrons,
      );
      final works = rowEdges(
        tester,
        text: find.text('TRACK 2 · Volume'),
        chevrons: chevrons,
      );
      expect(removed.dot, isNotNull);
      expect(removed.dot, works.dot);
      expect(removed.text, works.text);
      expect(removed.chevron.left, works.chevron.left);
      final row = tester.getRect(find.byKey(Key('midi_control_$goneKey')));
      final button = tester.getRect(
        find.byKey(Key('midi_control_choose_$goneKey')),
      );
      expect(button.center.dy, row.center.dy);
      expect(removed.chevron.center.dy, row.center.dy);
    });

    testWidgets('works again by itself when the effect comes back', (
      tester,
    ) async {
      final replaced = StreamController<void>.broadcast();
      addTearDown(replaced.close);
      when(() => looper.rigReplaced).thenAnswer((_) => replaced.stream);
      await pump(tester, savedMapping: lost());
      expect(find.byKey(const Key('midi_row_choose_m1')), findsOneWidget);
      when(() => looper.allTrackChains())
          .thenReturn(const {0: FxChainEnvelope()});
      when(() => looper.trackChainEnabled(any())).thenReturn(true);
      when(() => looper.trackEffects(0)).thenReturn([
        BuiltInEffect(type: TrackEffectType.drive, slotId: 'drive-1'),
      ]);
      replaced.add(null);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('midi_row_choose_m1')), findsNothing);
      expect(find.byKey(const Key('midi_row_warning_m1')), findsNothing);
      expect(find.byKey(const Key('midi_row_enable_m1')), findsOneWidget);
      expect(control.state.midiMappings.byId('m1'), lost());
    });
  });

  testWidgets('repair replaces a missing target only on Save, keeping range', (
    tester,
  ) async {
    final missing = MidiMapping(
      id: 'm1',
      source: _source,
      behavior: MidiBehavior.continuous,
      controls: [
        MidiParameterControl(key: 'retired:parameter', low: 0.3, high: 0.7),
      ],
    );
    await pump(tester, savedMapping: missing);
    expect(find.byKey(const Key('midi_row_warning_m1')), findsOneWidget);
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_control_retired:parameter');
    await tap(tester, 'midi_control_change_retired:parameter');
    await pickTrackVolume(tester, 3);
    expect(find.byKey(const Key('midi_editor_notice')), findsOneWidget);
    expect(control.state.midiMappings.byId('m1'), missing);
    await tap(tester, 'midi_save');
    expect(
      control.state.midiMappings.byId('m1')!.controls.single,
      MidiParameterControl(
        key: const TrackVolumeTarget(3).canonicalString(),
        low: 0.3,
        high: 0.7,
      ),
    );
    expect(find.byKey(const Key('midi_row_warning_m1')), findsNothing);
  });

  testWidgets('action mapping exposes button edges and refuses knob formats', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_knob_false');
    await tap(tester, 'midi_behavior_toggle');
    await tap(tester, 'midi_add_control');
    await tap(tester, 'midi_performance_actions');
    await tap(tester, 'pedal_choice_group_transport');
    await tap(tester, 'pedal_choice_command:undo');
    await tap(tester, 'midi_control_command:undo');
    await tap(tester, 'midi_trigger_command:undo_release');
    await tap(tester, 'setup_leading');
    await tap(tester, 'midi_knob_true');
    expect(find.byKey(const Key('midi_editor_notice')), findsOneWidget);
    await tap(tester, 'midi_format');
    await tap(tester, 'midi_format_cc14');
    expect(control.state.midiEdit!.learn, isNull);
    expect(find.byKey(const Key('midi_editor_notice')), findsOneWidget);
    await tap(tester, 'midi_save');
    final saved = control.state.midiMappings.byId('m1')!;
    expect(saved.behavior, MidiBehavior.toggle);
    expect(saved.source, _source);
    expect(
      saved.controls.whereType<MidiActionControl>().single.trigger,
      MidiEdge.release,
    );
  });

  testWidgets('pending Save locks route and editing until receipt', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    await tester.tap(find.byKey(const Key('midi_row_edit_m1')));
    await tester.pumpAndSettle();
    final gate = Completer<void>();
    store.gate = gate;
    await tester.tap(find.byKey(const Key('midi_save')));
    await tester.pump();
    expect(
      find.byWidgetPredicate((widget) => widget is PopScope && !widget.canPop),
      findsOneWidget,
    );
    expect(find.byType(AbsorbPointer), findsWidgets);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('midi_no_mappings')), findsNothing);
  });

  testWidgets('Back unwinds pickers without saving or learning out of sight', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    await tap(tester, 'midi_add_mapping');
    await tap(tester, 'setup_leading');
    expect(control.state.midiEdit, isNull);
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_channel');
    await tap(tester, 'setup_leading');
    await tap(tester, 'midi_format');
    await tap(tester, 'setup_leading');
    await tap(tester, 'midi_learn');
    await tap(tester, 'midi_add_control');
    expect(control.state.midiEdit!.learn, isNull);
    await receive(tester, ControllerSourceKind.midiCc, 29, 100);
    await tap(tester, 'expression_kind_recordedTrack');
    await tap(tester, 'expression_destination_track:1');
    await tap(tester, 'setup_leading');
    expect(
      find.byKey(const Key('expression_destination_track:1')),
      findsOneWidget,
    );
    await tap(tester, 'setup_leading');
    expect(find.byKey(const Key('midi_source_name')), findsOneWidget);
    // Learn stopped before CC 29 came, so nothing changed and Back leaves.
    await tap(tester, 'setup_leading');
    expect(find.byKey(const Key('leave_sheet')), findsNothing);
    expect(control.state.midiEdit, isNull);
    expect(control.state.midiMappings.byId('m1'), _mapping());
  });

  testWidgets('closing action choices preserves the saved target and range', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_add_control');
    await tap(tester, 'midi_performance_actions');
    // A tap outside the chooser leaves it unchanged.
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    await tap(tester, 'setup_leading');
    await tap(tester, 'midi_save');
    expect(control.state.midiMappings.byId('m1'), _mapping());
  });

  testWidgets('each card says where its own device stands, and an unplugged '
      "device's mappings stay reachable", (tester) async {
    when(() => devices.connection).thenReturn(
      const MidiConnection(
        devices: [
          MidiDevice(id: 'usb', name: 'USB controller'),
          MidiDevice(id: 'pads', name: 'Drum pads'),
        ],
        open: {'usb'},
        openErrors: {'pads': '3'},
        selectedId: 'usb',
        selectedName: 'USB controller',
      ),
    );
    final keys = _mapping().copyWith(
      source: MidiSource(
        device: 'keys',
        kind: ControllerSourceKind.midiCc,
        number: 64,
      ),
    );
    await pump(tester, savedMapping: keys);

    Finder status(String id, String text) => find.descendant(
      of: find.byKey(Key('midi_device_$id')),
      matching: find.text(text),
    );
    expect(status('usb', 'Connected'), findsOneWidget);
    expect(status('pads', 'Could not open'), findsOneWidget);
    expect(status('keys', 'Disconnected'), findsOneWidget);
    expect(status('keys', 'keys'), findsOneWidget);

    await tap(tester, 'midi_device_keys');
    verify(() => devices.select('keys')).called(1);
  });

  testWidgets('the editor names the device a mapping belongs to', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    await tap(tester, 'midi_row_edit_m1');
    expect(find.text('USB controller'), findsOneWidget);
  });

  testWidgets('an unfinished mapping stays with its device while another is '
      'selected or its own is unplugged and back', (tester) async {
    const second = MidiConnection(
      devices: [
        MidiDevice(id: 'usb', name: 'USB controller'),
        MidiDevice(id: 'pads', name: 'Drum pads'),
      ],
      open: {'usb', 'pads'},
      selectedId: 'usb',
      selectedName: 'USB controller',
    );
    when(() => devices.connection).thenReturn(second);
    await pump(tester, seeded: true);
    await tap(tester, 'midi_device_pads');
    verify(() => devices.select('pads')).called(1);
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_channel');
    await tap(tester, 'midi_channel_omni');
    connections.add(
      second.copyWith(selectedId: 'pads', selectedName: 'Drum pads'),
    );
    await tester.pumpAndSettle();
    expect(find.text('USB controller'), findsOneWidget);
    connections
      ..add(second.copyWith(open: {'pads'}, selectedId: 'pads'))
      ..add(second.copyWith(selectedId: 'pads'));
    await tester.pumpAndSettle();
    expect(control.state.midiEdit?.device, 'usb');
    await tap(tester, 'midi_save');
    final saved = control.state.midiMappings.byId('m1')!.source;
    expect(saved.device, 'usb');
    expect(saved.channel, isNull);
  });

  for (final status in [
    MidiConnectionStatus.error,
    MidiConnectionStatus.deviceGone,
  ]) {
    testWidgets(
      '$status retains missing controller mappings and disables Learn',
      (tester) async {
        final unavailable = MidiConnection(
          openErrors: {if (status == MidiConnectionStatus.error) 'usb': '5'},
          selectedId: 'usb',
          selectedName: 'USB controller',
        );
        when(() => devices.connection).thenReturn(unavailable);
        await pump(tester, seeded: true);
        expect(find.byKey(const Key('midi_device_usb')), findsOneWidget);
        expect(find.byKey(const Key('midi_row_warning_m1')), findsOneWidget);
        await tap(tester, 'midi_row_edit_m1');
        expect(
          tester
              .widget<SetupMorphButton>(find.byKey(const Key('midi_learn')))
              .onTap,
          isNull,
        );
        await tap(tester, 'midi_cancel');
        expect(control.state.midiMappings.byId('m1'), _mapping());
      },
    );
  }

  testWidgets('no controller prevents adding an unaddressable mapping', (
    tester,
  ) async {
    when(() => devices.connection).thenReturn(const MidiConnection());
    await pump(tester);
    expect(find.byKey(const Key('midi_no_devices')), findsOneWidget);
    expect(
      tester
          .widget<SetupButton>(find.byKey(const Key('midi_add_mapping')))
          .onTap,
      isNull,
    );
    expect(control.state.midiEdit, isNull);
  });

  testWidgets('an unreadable saved device shows the save failure', (
    tester,
  ) async {
    when(() => devices.connection).thenReturn(
      const MidiConnection(errorDetail: 'storage refused', pinUncertain: true),
    );
    await pump(tester);

    expect(find.byKey(const Key('midi_device_save_failed')), findsOneWidget);
    expect(find.text('Could not save MIDI device setting'), findsOneWidget);
    expect(find.byKey(const Key('midi_retry_device')), findsNothing);
  });

  testWidgets('unrelated successful control change does not hide device '
      'save failure', (tester) async {
    when(() => devices.connection)
        .thenReturn(const MidiConnection(pinUncertain: true));
    await pump(tester);
    expect(find.byKey(const Key('midi_device_save_failed')), findsOneWidget);

    await tap(tester, 'midi_listen_off');

    expect(control.state.midiControlEnabled, isFalse);
    expect(find.byKey(const Key('midi_device_save_failed')), findsOneWidget);
    expect(find.text('Could not save MIDI device setting'), findsOneWidget);
  });

  testWidgets('failed device selection stays visible and has a retry action', (
    tester,
  ) async {
    const choice = MidiConnection(
      devices: [
        MidiDevice(id: 'usb', name: 'USB controller'),
        MidiDevice(id: 'pads', name: 'Drum pads'),
      ],
      open: {'usb', 'pads'},
      selectedId: 'usb',
      selectedName: 'USB controller',
    );
    final failed = choice.copyWith(
      selectedId: 'pads',
      selectedName: 'Drum pads',
      pinUncertain: true,
    );
    when(() => devices.connection).thenReturn(choice);
    when(() => devices.select('pads')).thenAnswer((_) async {
      connections.add(failed);
      throw StateError('storage refused');
    });
    await pump(tester);
    await tap(tester, 'midi_device_pads');

    expect(find.byKey(const Key('midi_device_save_failed')), findsOneWidget);
    expect(find.byKey(const Key('midi_retry_device')), findsOneWidget);
    expect(find.text('Could not save MIDI device setting'), findsOneWidget);

    when(() => devices.select('pads')).thenAnswer((_) async {
      connections.add(failed.copyWith(pinUncertain: false, clearError: true));
    });
    await tap(tester, 'midi_retry_device');
    verify(() => devices.select('pads')).called(2);
    expect(find.byKey(const Key('midi_device_save_failed')), findsNothing);
    expect(find.byKey(const Key('midi_retry_device')), findsNothing);
  });

  testWidgets('reopened selected-device failure keeps Retry visible', (
    tester,
  ) async {
    when(() => devices.connection).thenReturn(
      const MidiConnection(
        devices: [MidiDevice(id: 'usb', name: 'USB controller')],
        open: {'usb'},
        selectedId: 'usb',
        selectedName: 'USB controller',
        pinUncertain: true,
      ),
    );
    await pump(tester);

    expect(find.byKey(const Key('midi_device_save_failed')), findsOneWidget);
    expect(find.byKey(const Key('midi_retry_device')), findsOneWidget);
  });

  testWidgets('failed remote Off leaves both choices open to try again', (
    tester,
  ) async {
    await pump(tester);
    store.refuse = true;
    await tester.tap(find.byKey(const Key('midi_listen_off')));
    await tester.pumpAndSettle();
    expect(control.state.midiControlEnabled, isTrue);
    expect(control.state.midiRemotePaused, isTrue);
    expect(find.text('Could not save MIDI control setting'), findsOneWidget);
    expect(find.text('Could not save MIDI device setting'), findsNothing);
    expect(_chosen(tester, 'midi_listen_on'), isFalse);
    expect(_chosen(tester, 'midi_listen_off'), isFalse);
    store.refuse = false;
    await tester.tap(find.byKey(const Key('midi_listen_off')));
    await tester.pumpAndSettle();
    expect(control.state.midiControlEnabled, isFalse);
    expect(control.state.midiRemotePaused, isTrue);
    expect(_chosen(tester, 'midi_listen_off'), isTrue);
    expect(find.byKey(const Key('midi_listen_notice')), findsNothing);
  });

  testWidgets('malformed saved payload needs deliberate confirmed reset', (
    tester,
  ) async {
    await pump(tester, malformed: true);
    expect(control.state.midiUnavailable, isTrue);
    expect(find.byKey(const Key('midi_add_mapping')), findsOneWidget);
    expect(find.byKey(const Key('midi_storage_notice')), findsNothing);
    expect(
      find.byKey(const Key('midi_configuration_unavailable')),
      findsOneWidget,
    );
    store.refuse = true;
    await tester.tap(find.byKey(const Key('midi_reset_configuration')));
    await tester.pumpAndSettle();
    expect(control.state.midiUnavailable, isTrue);
    expect(await store.getString('midi.configuration'), '{bad json');
    store.refuse = false;
    await tester.tap(find.byKey(const Key('midi_reset_configuration')));
    await tester.pumpAndSettle();
    expect(control.state.midiUnavailable, isFalse);
    expect(control.state.midiMappings.mappings, isEmpty);
    expect(find.byKey(const Key('midi_add_mapping')), findsOneWidget);
  });

  testWidgets('old route disposal cannot end a newer editor owner', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    await tester.tap(find.byKey(const Key('midi_row_edit_m1')));
    await tester.pumpAndSettle();
    final newer = Object();
    control.beginMidiEdit(device: 'usb', owner: newer);
    await tester.pumpWidget(const SizedBox());
    expect(control.state.midiEdit?.owner, same(newer));
  });

  testWidgets('keyboard Enter opens the focused mapping row', (tester) async {
    await pump(tester, seeded: true);
    final row = find.descendant(
      of: find.byKey(const Key('midi_row_edit_m1')),
      matching: find.byType(FadeTransition),
    );
    Focus.of(tester.element(row.first)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('midi_source_name')), findsOneWidget);
  });

  testWidgets('stale action picker result cannot retarget a newer owner', (
    tester,
  ) async {
    final missing = MidiMapping(
      id: 'm1',
      source: _source,
      behavior: MidiBehavior.momentary,
      controls: [
        MidiActionControl(key: 'retired:action', trigger: MidiEdge.release),
      ],
    );
    await pump(tester, savedMapping: missing);
    await tester.tap(find.byKey(const Key('midi_row_edit_m1')));
    await tester.pumpAndSettle();
    await tap(tester, 'midi_control_retired:action');
    await tester.tap(
      find.byKey(const Key('midi_control_change_retired:action')),
    );
    await tester.pumpAndSettle();
    final newer = Object();
    control.beginMidiEdit(device: 'usb', owner: newer);
    Navigator.of(
      tester.element(find.byKey(const Key('pedal_choice_picker'))),
    ).pop(
      PedalChoiceResult<ControlAction?>(ControlAction.tryParse('command:undo')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('midi_control_change_retired:action')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('midi_control_command:undo')), findsNothing);
  });

  testWidgets('repairing an unavailable action keeps its release edge', (
    tester,
  ) async {
    final missing = MidiMapping(
      id: 'm1',
      source: _source,
      behavior: MidiBehavior.momentary,
      controls: [
        MidiActionControl(key: 'retired:action', trigger: MidiEdge.release),
      ],
    );
    await pump(tester, savedMapping: missing);
    await tester.tap(find.byKey(const Key('midi_row_edit_m1')));
    await tester.pumpAndSettle();
    await tap(tester, 'midi_control_retired:action');
    await tap(tester, 'midi_control_change_retired:action');
    Navigator.of(
      tester.element(find.byKey(const Key('pedal_choice_picker'))),
    ).pop(
      PedalChoiceResult<ControlAction?>(ControlAction.tryParse('command:undo')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('midi_control_command:undo')), findsOneWidget);
    await tap(tester, 'midi_control_command:undo');
    expect(_chosen(tester, 'midi_trigger_command:undo_release'), isTrue);
    await tap(tester, 'setup_leading');
    await tester.tap(find.byKey(const Key('midi_save')));
    await tester.pumpAndSettle();
    final saved = control.state.midiMappings.byId('m1')!;
    expect((saved.controls.single as MidiActionControl).key, 'command:undo');
    expect(
      (saved.controls.single as MidiActionControl).trigger,
      MidiEdge.release,
    );
  });

  testWidgets('double tap resets both range endpoints in the draft only', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    await tester.tap(find.byKey(const Key('midi_row_edit_m1')));
    await tester.pumpAndSettle();
    final key = const TrackVolumeTarget(0).canonicalString();
    await tap(tester, 'midi_control_$key');
    final low = find.descendant(
      of: find.byKey(Key('midi_range_low_$key')),
      matching: find.byType(LoopSlider),
    );
    final high = find.descendant(
      of: find.byKey(Key('midi_range_high_$key')),
      matching: find.byType(LoopSlider),
    );
    await tester.tap(low);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(low);
    await tester.pumpAndSettle();
    expect(tester.widget<LoopSlider>(low).value, 0);
    expect(
      (control.state.midiMappings.byId('m1')!.controls.single
              as MidiParameterControl)
          .low,
      0.2,
    );
    await tester.tap(high);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(high);
    await tester.pumpAndSettle();
    // The level fader's default top is unity, not +6 dB.
    final top = const TrackVolumeTarget(0).mappingTop;
    expect(tester.widget<LoopSlider>(high).value, top);
    expect(
      (control.state.midiMappings.byId('m1')!.controls.single
              as MidiParameterControl)
          .high,
      0.8,
    );
    await tap(tester, 'setup_leading');
    await tester.tap(find.byKey(const Key('midi_save')));
    await tester.pumpAndSettle();
    final saved =
        control.state.midiMappings.byId('m1')!.controls.single
            as MidiParameterControl;
    expect((saved.low, saved.high), (0, top));
  });

  testWidgets('level faders cap the top endpoint at unity, others do not', (
    tester,
  ) async {
    const track = TrackVolumeTarget(0);
    const lane = LaneVolumeTarget(0, 0);
    const master = MasterGainTarget();
    final unity = track.mappingTop;
    expect(unity, lessThan(1));
    final mapping = MidiMapping(
      id: 'm1',
      source: _source,
      behavior: MidiBehavior.continuous,
      controls: [
        // A stored top between unity and full travel plays as before.
        MidiParameterControl(key: track.canonicalString(), low: 0, high: 0.95),
        MidiParameterControl(key: lane.canonicalString(), low: 0, high: 0.95),
        MidiParameterControl(key: master.canonicalString(), low: 0, high: 0.5),
      ],
    );
    await pump(tester, savedMapping: mapping);
    await tap(tester, 'midi_row_edit_m1');
    Finder high(ControlValueTarget target) => find.descendant(
      of: find.byKey(Key('midi_range_high_${target.canonicalString()}')),
      matching: find.byType(LoopSlider),
    );
    final expected = {track: unity, lane: lane.mappingTop, master: 1.0};
    expect(lane.mappingTop, unity);
    for (final MapEntry(key: target, value: max) in expected.entries) {
      await tap(tester, 'midi_control_${target.canonicalString()}');
      await tester.pumpAndSettle();
      expect(tester.widget<LoopSlider>(high(target)).max, max);
      final rect = tester.getRect(high(target));
      // A touch near the right end lands at the max, not past it.
      await tester.tapAt(Offset(rect.left + rect.width * 0.97, rect.center.dy));
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        tester.widget<LoopSlider>(high(target)).value,
        max < 1 ? max : closeTo(0.97, 0.01),
      );
      // Drag well past the right edge: the slider stops at its max.
      await tester.dragFrom(rect.center, const Offset(2000, 0));
      await tester.pumpAndSettle();
      expect(tester.widget<LoopSlider>(high(target)).value, max);
      await tap(tester, 'setup_leading');
    }
    await tap(tester, 'midi_save');
    final saved = control.state.midiMappings
        .byId('m1')!
        .controls
        .cast<MidiParameterControl>();
    expect(saved.map((control) => control.high), [unity, unity, 1]);
  });

  testWidgets('Escape and focus loss restore unfinished range preview', (
    tester,
  ) async {
    await pump(tester, seeded: true);
    await tester.tap(find.byKey(const Key('midi_row_edit_m1')));
    await tester.pumpAndSettle();
    final key = const TrackVolumeTarget(0).canonicalString();
    await tap(tester, 'midi_control_$key');
    final low = find.descendant(
      of: find.byKey(Key('midi_range_low_$key')),
      matching: find.byType(LoopSlider),
    );
    final high = find.descendant(
      of: find.byKey(Key('midi_range_high_$key')),
      matching: find.byType(LoopSlider),
    );
    Focus.of(
      tester.element(
        find.descendant(of: low, matching: find.byType(GestureDetector)).first,
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(tester.widget<LoopSlider>(low).value, closeTo(0.21, 0.0001));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(tester.widget<LoopSlider>(low).value, 0.2);

    Focus.of(
      tester.element(
        find.descendant(of: high, matching: find.byType(GestureDetector)).first,
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(tester.widget<LoopSlider>(high).value, closeTo(0.79, 0.0001));
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(tester.widget<LoopSlider>(high).value, 0.8);
    final confirmed =
        control.state.midiMappings.byId('m1')!.controls.single
            as MidiParameterControl;
    expect((confirmed.low, confirmed.high), (0.2, 0.8));

    Focus.of(
      tester.element(
        find.descendant(of: low, matching: find.byType(GestureDetector)).first,
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(tester.widget<LoopSlider>(low).value, closeTo(0.21, 0.0001));
    await tap(tester, 'setup_leading');
    await tester.tap(find.byKey(const Key('midi_save')));
    await tester.pumpAndSettle();
    final saved =
        control.state.midiMappings.byId('m1')!.controls.single
            as MidiParameterControl;
    expect(saved.low, closeTo(0.21, 0.0001));
    expect(saved.high, 0.8);
  });

  testWidgets('Back asks before dropping a changed draft (SEG-140)', (
    tester,
  ) async {
    await pump(tester, seeded: true, routeEntry: true);
    unawaited(openMidiControls());
    await tester.pumpAndSettle();
    // An unchanged draft leaves at once.
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'setup_leading');
    expect(find.byKey(const Key('leave_sheet')), findsNothing);
    expect(control.state.midiEdit, isNull);
    // A changed one asks; Cancel stays with the draft.
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_learn');
    await receive(tester, ControllerSourceKind.midiCc, 29, 100);
    await tester.pumpAndSettle();
    await tap(tester, 'setup_leading');
    expect(find.byKey(const Key('leave_sheet')), findsOneWidget);
    await tap(tester, 'leave_cancel');
    expect(find.byKey(const Key('leave_sheet')), findsNothing);
    expect(find.byKey(const Key('midi_source_name')), findsOneWidget);
    expect(control.state.midiEdit, isNotNull);
    // Don't save drops it and keeps the saved mapping.
    await tap(tester, 'setup_leading');
    await tap(tester, 'leave_discard');
    expect(control.state.midiEdit, isNull);
    expect(control.state.midiMappings.byId('m1'), _mapping());
    // Save on the question saves it and goes back to the list.
    await tap(tester, 'midi_row_edit_m1');
    await tap(tester, 'midi_learn');
    await receive(tester, ControllerSourceKind.midiCc, 29, 100);
    await tester.pumpAndSettle();
    await tap(tester, 'setup_leading');
    await tap(tester, 'leave_save');
    expect(control.state.midiEdit, isNull);
    expect(control.state.midiMappings.byId('m1'), isNot(_mapping()));
    // Back on the list closes the page.
    await tap(tester, 'setup_leading');
    expect(find.text('Stage root'), findsOneWidget);
    expect(find.byKey(const Key('midi_controls_page')), findsNothing);
  });

  testWidgets('activation endpoints are binary and remain a draft until Save', (
    tester,
  ) async {
    const activation = FxChainTarget(FxAddress(stage: FxStage.allTracks));
    when(() => looper.allTracksEffects).thenReturn(const []);
    when(() => looper.allTracksChainEnabled).thenReturn(true);
    final saved = MidiMapping(
      id: 'm1',
      source: _source,
      behavior: MidiBehavior.momentary,
      controls: [
        MidiParameterControl(
          key: activation.canonicalString(),
          low: 0,
          high: 1,
        ),
      ],
    );
    await pump(tester, savedMapping: saved);
    await tester.tap(find.byKey(const Key('midi_row_edit_m1')));
    await tester.pumpAndSettle();
    final key = activation.canonicalString();
    await tap(tester, 'midi_control_$key');
    expect(find.byType(LoopSlider), findsNothing);
    await tester.tap(find.byKey(Key('midi_low_${key}_true')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('midi_high_${key}_false')));
    await tester.pumpAndSettle();
    expect(control.state.midiMappings.byId('m1'), saved);
    await tap(tester, 'setup_leading');
    await tester.tap(find.byKey(const Key('midi_save')));
    await tester.pumpAndSettle();
    final persisted =
        control.state.midiMappings.byId('m1')!.controls.single
            as MidiParameterControl;
    expect(persisted.low, 1);
    expect(persisted.high, 0);
  });

  testWidgets('saved FX activation stays available and can be authored', (
    tester,
  ) async {
    const activation = FxChainTarget(FxAddress(stage: FxStage.allTracks));
    when(() => looper.allMonitors()).thenReturn(const {});
    when(() => looper.allLaneChains()).thenReturn(const {});
    when(() => looper.allTracksEffects).thenReturn(const []);
    when(() => looper.allTracksChainEnabled).thenReturn(true);
    final saved = MidiMapping(
      id: 'm1',
      source: _source,
      behavior: MidiBehavior.toggle,
      controls: [
        MidiParameterControl(
          key: activation.canonicalString(),
          low: 0,
          high: 1,
        ),
      ],
    );
    await pump(tester, savedMapping: saved);
    expect(find.byKey(const Key('midi_row_warning_m1')), findsNothing);
    await tester.tap(find.byKey(const Key('midi_row_edit_m1')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(Key('midi_control_${activation.canonicalString()}')),
      findsOneWidget,
    );
    await tap(tester, 'midi_control_${activation.canonicalString()}');
    await tester.tap(
      find.byKey(Key('midi_control_remove_${activation.canonicalString()}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('midi_add_control')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('expression_kind_recordedTrack')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('expression_destination_allTracks')),
      250,
      scrollable: find
          .descendant(
            of: find.byType(GridView),
            matching: find.byType(Scrollable),
          )
          .last,
    );
    await tester.ensureVisible(
      find.byKey(const Key('expression_destination_allTracks')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('expression_destination_allTracks')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(Key('external_pick_${externalControlKey(activation)}')),
      150,
      scrollable: find.byType(Scrollable).last,
    );
    expect(
      find.byKey(Key('external_pick_${externalControlKey(activation)}')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(Key('external_pick_${externalControlKey(activation)}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('midi_save')));
    await tester.pumpAndSettle();
    expect(
      (control.state.midiMappings.byId('m1')!.controls.single
              as MidiParameterControl)
          .key,
      activation.canonicalString(),
    );
  });

  testWidgets('a While held note on a control that cannot hold it says why '
      'and cannot be saved', (tester) async {
    const key = 'instrument:a:notes:60:held';
    await pump(
      tester,
      savedMapping: MidiMapping(
        id: 'm1',
        source: _source,
        behavior: MidiBehavior.momentary,
        controls: [MidiActionControl(key: key, trigger: MidiEdge.release)],
      ),
    );
    await tap(tester, 'midi_row_edit_m1');
    expect(
      find.text('While held needs a momentary Note or CC, on Pressed.'),
      findsOneWidget,
    );
    expect(
      tester.widget<SetupButton>(find.byKey(const Key('midi_save'))).onTap,
      isNull,
    );
  });
}

/// Whether the Listen to MIDI option [key] is the chosen one.
bool _chosen(WidgetTester tester, String key) =>
    tester.widget<SetupOption>(find.byKey(Key(key))).selected!;
