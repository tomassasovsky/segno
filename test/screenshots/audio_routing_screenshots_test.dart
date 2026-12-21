@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/audio_setup/view/input_setup_page.dart';
import 'package:segno/audio_setup/view/output_setup_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/view/audio_routing/audio_routing_page.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/test_log.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

/// A four-in, four-out rig with two tracks recording, as the pen's examples
/// draw: track 0 takes inputs 1 and 2, track 1 takes input 3.
const _rig = LooperState(
  tracks: [
    Track(
      state: TrackState.playing,
      lanes: [Lane(inputChannel: 0), Lane(inputChannel: 1)],
    ),
    Track(channel: 1, lanes: [Lane(inputChannel: 2, outputMask: 0xC)]),
  ],
  status: EngineStatus(
    isConnected: true,
    devicePresent: true,
    deviceName: 'Scarlett 18i20',
    inputChannels: 4,
    outputChannels: 4,
  ),
  outputBusCount: 2,
);

/// The console's interface: a Scarlett 4i4 3rd Gen with input 1 on Inst and
/// the shared 48 V switch on for the vocal microphone (#1646).
const _fourI4 = InterfaceInputs(
  status: InterfaceInputsStatus.controls,
  inputs: [
    InterfaceInput(
      level: InputLevel.inst,
      pad: false,
      air: InputAir.off,
      phantomSwitch: 0,
    ),
    InterfaceInput(
      level: InputLevel.line,
      pad: false,
      air: InputAir.presence,
      phantomSwitch: 0,
    ),
  ],
  phantomSwitches: [PhantomSwitch(firstInput: 0, lastInput: 1, on: true)],
);

/// A Scarlett 4i4 4th Gen: three-way Air and one 48 V switch per input.
const _fourI4Gen4 = InterfaceInputs(
  status: InterfaceInputsStatus.controls,
  inputs: [
    InterfaceInput(
      level: InputLevel.inst,
      air: InputAir.presenceDrive,
      airThreeWay: true,
      phantomSwitch: 0,
    ),
    InterfaceInput(
      level: InputLevel.line,
      air: InputAir.off,
      airThreeWay: true,
      phantomSwitch: 1,
    ),
  ],
  phantomSwitches: [
    PhantomSwitch(firstInput: 0, lastInput: 0, on: false),
    PhantomSwitch(firstInput: 1, lastInput: 1, on: false),
  ],
);

/// The instruments the routing goldens show (#1197), in slot order.
const _instrumentNames = [
  'Electric keys',
  'Acoustic kit',
  'Warm pad',
  'Bass synth',
  'Strings',
  'Lead synth',
  'Organ',
  'Bells',
];

/// [count] instruments in the first slots.
List<LiveSource> _instruments(int count) => [
  for (var slot = 0; slot < count; slot++)
    LiveSource.instrument(
      slot: slot,
      instrument: 'instrument-$slot',
      name: _instrumentNames[slot],
    ),
];

/// A removed instrument whose recording track 0 still names.
const _removedPad = LiveSource.removedInstrument(slot: 2, name: 'Old pad');

/// A rig on an interface with [inputs] jacks and [sources] instruments,
/// track 0 recording from [lanes], capturing when [recording].
LooperState _instrumentRig({
  required int inputs,
  required List<LiveSource> sources,
  List<Lane> lanes = const [Lane(inputChannel: 0), Lane(inputChannel: 1)],
  bool recording = false,
}) => LooperState(
  tracks: [
    Track(
      state: recording ? TrackState.recording : TrackState.playing,
      lanes: lanes,
    ),
    const Track(channel: 1, lanes: [Lane(inputChannel: 2, outputMask: 0xC)]),
  ],
  status: EngineStatus(
    isConnected: true,
    devicePresent: true,
    deviceName: 'Scarlett 18i20',
    inputChannels: inputs,
    outputChannels: 4,
  ),
  outputBusCount: 2,
  liveSources: [
    for (var input = 0; input < inputs; input++) LiveSource.device(input),
    ...sources,
  ],
);

/// Scrolls the row [row] until the card [card] is wholly on screen.
Future<void> _showCard(WidgetTester tester, String row, String card) async {
  final target = find.byKey(Key(card));
  await tester.scrollUntilVisible(
    target,
    300,
    scrollable: find.descendant(
      of: find.byKey(Key(row)),
      matching: find.byType(Scrollable),
    ),
  );
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
}

void main() {
  late TempoSettings tempoOwner;

  setUpAll(() async {
    registerFallbackValue(const LooperInputPanChanged(0, pan: 0));
    registerFallbackValue(MonitorMode.off);
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  late _MockLooperBloc bloc;
  late _MockLooperRepository repository;
  late SettingsRepository settings;
  late StreamController<int> monitorChanges;
  late StreamController<int> monitorParams;
  late InterfaceInputs interfaceInputs;

  setUp(() {
    bloc = _MockLooperBloc();
    repository = _MockLooperRepository();
    // The jacks' live levels, which the meters read apart from the state
    // (#1301).
    when(() => repository.meters).thenReturn(
      const MeterLevels(
        inputPeaks: [0.5, 0.12, 0, 0],
        outputPeaks: [0.35, 0.28, 0, 0],
      ),
    );
    when(() => repository.meterLevels)
        .thenAnswer((_) => const Stream<MeterLevels>.empty());
    when(() => repository.sessionRevision).thenReturn(0);
    when(() => repository.recordStartSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.clickModeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.clickVolumeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.recordTimingFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.lengthSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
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
    settings = SettingsRepository(store: FakeKeyValueStore());
    monitorChanges = StreamController<int>.broadcast();
    monitorParams = StreamController<int>.broadcast();
    when(() => repository.fxReplayConfirmed).thenAnswer(
      (_) => const Stream<({int mixGeneration, int sessionRevision})>.empty(),
    );
    addTearDown(monitorChanges.close);
    addTearDown(monitorParams.close);
    when(() => repository.looperState)
        .thenAnswer((_) => const Stream<LooperState>.empty());
    when(() => repository.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => repository.state).thenReturn(_rig);
    when(() => repository.mixGeneration).thenReturn(0);
    when(() => repository.monitorChanges)
        .thenAnswer((_) => monitorChanges.stream);
    when(() => repository.monitorParamChanges)
        .thenAnswer((_) => monitorParams.stream);
    when(() => repository.allMonitors()).thenReturn(const {});
    interfaceInputs = _fourI4;
    when(() => repository.readInterfaceInputs())
        .thenAnswer((_) async => interfaceInputs);
    when(
      () => repository.setMonitorInputMode(
        input: any(named: 'input'),
        mode: any(named: 'mode'),
      ),
    ).thenReturn(EngineResult.ok);
    when(() => repository.fxRecipesSettled).thenReturn(true);
    when(() => repository.monitorEffects(any())).thenReturn(const []);
    when(() => repository.monitorChainEnabled(any())).thenReturn(true);
  });

  Future<void> pump(
    WidgetTester tester, {
    AudioRoutingTab tab = AudioRoutingTab.record,
    LooperState state = _rig,
    Widget? page,
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    when(() => bloc.state).thenReturn(state);
    whenListen(bloc, const Stream<LooperState>.empty(), initialState: state);
    final inputs = InputsCubit(repository: repository, settings: settings);
    final outputs = OutputsCubit(repository: repository, settings: settings);
    final monitors = MonitorCubit(
      fxPersistence: FxChainPersistence(looper: repository),
      mixSettings: testMixSettings(repository),
      repository: repository,
      settings: settings,
    );
    tempoOwner = TempoSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
    );
    final closeTempoOwner = tempoOwner.close;
    addTearDown(() => unawaited(closeTempoOwner()));
    final tempo = TempoCubit(settings: tempoOwner);
    final tracks = TracksCubit(settings: settings);
    for (final cubit in <BlocBase<Object?>>[
      inputs,
      outputs,
      monitors,
      tempo,
      tracks,
    ]) {
      addTearDown(() => unawaited(cubit.close()));
    }
    await inputs.rename(0, 'Acoustic guitar');
    await inputs.rename(1, 'Lead vocal microphone');
    await inputs.rename(2, 'Keyboard left');
    await outputs.rename(0, 'Main output');
    await outputs.rename(1, 'Monitor output');
    await tracks.rename(0, 'drums');

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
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
        home: RepositoryProvider<LooperRepository>.value(
          value: repository,
          child: MultiBlocProvider(
            providers: [
              BlocProvider<LooperBloc>.value(value: bloc),
              BlocProvider.value(value: inputs),
              BlocProvider.value(value: outputs),
              BlocProvider.value(value: monitors),
              BlocProvider.value(value: tempo),
              BlocProvider.value(value: tracks),
              BlocProvider(create: (_) => NoticesCubit()),
            ],
            child: page ?? AudioRoutingPage(initial: tab),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Input setup', (tester) async {
    await pump(tester, page: const InputSetupPage());
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/input_setup.png'),
    );
  }, skip: !rendersScreenshots);

  // Appearance › Setup opens as › Sheet: each page at full size in the
  // sheet, its body scrolling.
  testWidgets('Input setup in the Setup sheet', (tester) async {
    await pump(tester, page: const SetupSheetPage(child: InputSetupPage()));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_sheet_inputs.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Output setup in the Setup sheet', (tester) async {
    await pump(tester, page: const SetupSheetPage(child: OutputSetupPage()));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_sheet_outputs.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Input setup, one input', (tester) async {
    await pump(tester, page: const InputSetupPage());
    await tester.tap(find.byKey(const Key('input_row_0')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/input_setup_input.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Input setup, 48 V confirmation', (tester) async {
    interfaceInputs = const InterfaceInputs(
      status: InterfaceInputsStatus.controls,
      inputs: [
        InterfaceInput(
          level: InputLevel.line,
          pad: false,
          air: InputAir.off,
          phantomSwitch: 0,
        ),
        InterfaceInput(
          level: InputLevel.line,
          pad: false,
          air: InputAir.off,
          phantomSwitch: 0,
        ),
      ],
      phantomSwitches: [PhantomSwitch(firstInput: 0, lastInput: 1, on: false)],
    );
    await pump(tester, page: const InputSetupPage());
    await tester.tap(find.byKey(const Key('input_phantom_0')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/input_setup_phantom.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Input setup, three-way Air', (tester) async {
    interfaceInputs = _fourI4Gen4;
    await pump(tester, page: const InputSetupPage());
    await tester.tap(find.byKey(const Key('input_row_0')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/input_setup_air.png'),
    );
  }, skip: !rendersScreenshots);

  // An input whose only switch is 48 V: its label starts on the column
  // line, and every card keeps its ordinal and name on the same lines as
  // the tagged ones (#1672).
  testWidgets('Input setup, 48 V the only switch', (tester) async {
    interfaceInputs = const InterfaceInputs(
      status: InterfaceInputsStatus.controls,
      inputs: [
        InterfaceInput(level: InputLevel.inst, pad: false, air: InputAir.off),
        InterfaceInput(level: InputLevel.line, pad: false, air: InputAir.off),
        InterfaceInput(phantomSwitch: 0),
        InterfaceInput(phantomSwitch: 0),
      ],
      phantomSwitches: [PhantomSwitch(firstInput: 2, lastInput: 3, on: true)],
    );
    await pump(tester, page: const InputSetupPage());
    await tester.tap(find.byKey(const Key('input_row_2')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/input_setup_phantom_only.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Input setup, locked', (tester) async {
    await pump(
      tester,
      page: const InputSetupPage(),
      state: const LooperState(
        tracks: [
          Track(
            state: TrackState.recording,
            lanes: [Lane(inputChannel: 0), Lane(inputChannel: 1)],
          ),
          Track(channel: 1, lanes: [Lane(inputChannel: 2, outputMask: 0xC)]),
        ],
        status: EngineStatus(
          isConnected: true,
          devicePresent: true,
          deviceName: 'Scarlett 18i20',
          inputChannels: 4,
          outputChannels: 4,
        ),
        outputBusCount: 2,
      ),
    );
    await tester.tap(find.byKey(const Key('input_row_0')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/input_setup_locked.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Input setup, no switches', (tester) async {
    interfaceInputs = InterfaceInputs.none;
    await pump(tester, page: const InputSetupPage());
    await tester.tap(find.byKey(const Key('input_row_0')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/input_setup_none.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Input setup, setup mode', (tester) async {
    interfaceInputs = const InterfaceInputs(
      status: InterfaceInputsStatus.setupMode,
    );
    await pump(tester, page: const InputSetupPage());
    await tester.tap(find.byKey(const Key('input_row_0')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/input_setup_setup_mode.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Recording inputs', (tester) async {
    await pump(tester);
    await expectLater(
      find.byType(AudioRoutingPage),
      matchesGoldenFile('goldens/audio_routing_recording_inputs.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Output routing', (tester) async {
    await pump(tester, tab: AudioRoutingTab.outputs);
    await expectLater(
      find.byType(AudioRoutingPage),
      matchesGoldenFile('goldens/audio_routing_output_routing.png'),
    );
  }, skip: !rendersScreenshots);

  // Instruments (#1197). The pen's section 21 draws no instrument; the cards
  // follow `audio-routing-study.js`, "Instrument" where a port number shows.
  testWidgets('Recording inputs, instruments', (tester) async {
    await pump(
      tester,
      state: _instrumentRig(
        inputs: 4,
        sources: [..._instruments(2), _removedPad],
        lanes: [
          const Lane(inputChannel: 0),
          const Lane(inputChannel: kInstrumentSourceBase),
          Lane(inputChannel: _removedPad.source),
        ],
      ),
    );
    await _showCard(
      tester,
      'routing_record_cards',
      'routing_record_card_${_removedPad.source}',
    );
    await expectLater(
      find.byType(AudioRoutingPage),
      matchesGoldenFile(
        'goldens/audio_routing_recording_inputs_instruments.png',
      ),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Recording inputs, 18 inputs and eight instruments', (
    tester,
  ) async {
    await pump(
      tester,
      state: _instrumentRig(
        inputs: 18,
        sources: _instruments(8),
        lanes: [
          const Lane(inputChannel: 17),
          const Lane(inputChannel: kInstrumentSourceBase + 5),
        ],
      ),
    );
    await _showCard(
      tester,
      'routing_record_cards',
      'routing_record_card_${kInstrumentSourceBase + 7}',
    );
    await expectLater(
      find.byType(AudioRoutingPage),
      matchesGoldenFile(
        'goldens/audio_routing_recording_inputs_18_instruments.png',
      ),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Recording inputs, locked, instruments', (tester) async {
    await pump(
      tester,
      state: _instrumentRig(
        inputs: 4,
        sources: _instruments(2),
        lanes: [
          const Lane(inputChannel: 0),
          const Lane(inputChannel: kInstrumentSourceBase),
        ],
        recording: true,
      ),
    );
    await _showCard(
      tester,
      'routing_record_cards',
      'routing_record_card_${kInstrumentSourceBase + 1}',
    );
    await expectLater(
      find.byType(AudioRoutingPage),
      matchesGoldenFile(
        'goldens/audio_routing_recording_locked_instruments.png',
      ),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Output routing, instrument', (tester) async {
    await pump(
      tester,
      tab: AudioRoutingTab.outputs,
      state: _instrumentRig(inputs: 4, sources: _instruments(2)),
    );
    await tester.tap(
      find.byKey(const Key('routing_source_input_$kInstrumentSourceBase')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('routing_monitor_on')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(AudioRoutingPage),
      matchesGoldenFile('goldens/audio_routing_output_routing_instrument.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Output routing, 18 inputs and eight instruments', (
    tester,
  ) async {
    await pump(
      tester,
      tab: AudioRoutingTab.outputs,
      state: _instrumentRig(inputs: 18, sources: _instruments(8)),
    );
    const last = 'routing_source_input_${kInstrumentSourceBase + 7}';
    await _showCard(tester, 'routing_live_sources', last);
    await tester.tap(
      find.byKey(
        const Key('routing_source_input_${kInstrumentSourceBase + 6}'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('routing_monitor_on')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(AudioRoutingPage),
      matchesGoldenFile('goldens/audio_routing_live_inputs_18_instruments.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Output routing, Auto monitoring an instrument', (tester) async {
    await pump(
      tester,
      tab: AudioRoutingTab.outputs,
      state: _instrumentRig(inputs: 4, sources: _instruments(2)),
    );
    await tester.tap(
      find.byKey(const Key('routing_source_input_$kInstrumentSourceBase')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('routing_monitor_auto')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(AudioRoutingPage),
      matchesGoldenFile('goldens/audio_routing_auto_monitoring_instrument.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Output setup', (tester) async {
    await pump(
      tester,
      state: LooperState(
        tracks: _rig.tracks,
        status: _rig.status,
        outputBusCount: 2,
        outputSetup: const OutputSetup(
          buses: {1: OutputBus(mono: true, level: 0.8)},
        ),
      ),
      page: const OutputSetupPage(),
    );
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/output_setup.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Input names', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('routing_names_action')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(AudioRoutingPage),
      matchesGoldenFile('goldens/audio_routing_input_names.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Output names', (tester) async {
    await pump(tester, tab: AudioRoutingTab.outputs);
    await tester.tap(find.byKey(const Key('routing_names_action')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(AudioRoutingPage),
      matchesGoldenFile('goldens/audio_routing_output_names.png'),
    );
  }, skip: !rendersScreenshots);
}
