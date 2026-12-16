import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_labels.dart';
import 'package:segno/looper/view/audio_routing/audio_routing_widgets.dart';
import 'package:segno/looper/view/fx/fx_chain_power.dart';
import 'package:segno/looper/view/fx/fx_chain_strip.dart';
import 'package:segno/looper/view/fx/fx_effect_editor.dart';
import 'package:segno/looper/view/fx/fx_library_page.dart';
import 'package:segno/looper/view/fx/fx_page.dart';
import 'package:segno/looper/view/fx/fx_pedal_assignments_page.dart';
import 'package:segno/looper/view/fx/fx_rack_editor.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_face.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_pedal.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_spec.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../../helpers/double_tap.dart';
import '../../../helpers/helpers.dart';
import '../../../helpers/test_log.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

class _MockControlCubit extends MockCubit<ControlState> implements ControlCubit;

BuiltInEffect _fx(
  String slot,
  TrackEffectType type, {
  bool enabled = true,
  FxPlacement placement = FxPlacement.post,
  FxChannels channels = FxChannels.defaults,
}) => BuiltInEffect(
  type: type,
  slotId: slot,
  enabled: enabled,
  placement: placement,
  channels: channels,
);

/// One module of the rack [rackId].
BuiltInEffect _module(
  String slot,
  TrackEffectType type, {
  required String rackId,
  String rackName = 'Funk Wah',
  String? module,
  bool enabled = true,
  FxPlacement placement = FxPlacement.post,
  FxChannels channels = FxChannels.defaults,
}) => BuiltInEffect(
  type: type,
  slotId: slot,
  enabled: enabled,
  placement: placement,
  channels: channels,
  module: module,
  rack: FxRack(id: rackId, name: rackName, art: 'guitar'),
);

/// A rig whose track 0 carries a rack of three pedals followed by one
/// standalone effect, both Post, plus a Pre standalone ahead of them.
final _rackRig = LooperState(
  tracks: [
    Track(
      state: TrackState.playing,
      lengthFrames: 48000,
      lanes: const [Lane(inputChannel: 0, lengthFrames: 48000)],
      effects: [
        _fx('p1', TrackEffectType.filter, placement: FxPlacement.pre),
        _module('r1a', TrackEffectType.delay, rackId: 'R1', module: 'Delay'),
        // A pedal this build has no effect for: it keeps its catalogue name
        // and becomes a passthrough entry.
        _module('r1b', TrackEffectType.none, rackId: 'R1', module: 'Pumper'),
        _module('r1c', TrackEffectType.reverb, rackId: 'R1', module: 'Reverb'),
        _fx('s1', TrackEffectType.echo),
      ],
    ),
  ],
  status: const EngineStatus(
    isConnected: true,
    devicePresent: true,
    deviceName: 'Scarlett 18i20',
    inputChannels: 4,
    outputChannels: 4,
  ),
  outputBusCount: 2,
);

/// A four-in, four-out rig with two tracks recording, as the pen's examples
/// draw: track 0 takes inputs 1 and 2, track 1 takes input 3. Track 0 carries
/// a chain that straddles both stages, so the strip has a break to draw.
final _rig = LooperState(
  tracks: [
    Track(
      state: TrackState.playing,
      lengthFrames: 48000,
      lanes: [
        Lane(
          inputChannel: 0,
          lengthFrames: 48000,
          effects: [_fx('l1', TrackEffectType.drive)],
        ),
        const Lane(inputChannel: 1, lengthFrames: 48000),
      ],
      effects: [
        _fx(
          't1',
          TrackEffectType.filter,
          placement: FxPlacement.pre,
          // Off its defaults, so a write that replaces the whole value
          // instead of copying it loses something a test can see.
          channels: const FxChannels(
            input: FxChannelInput.monoSum,
            placement: -0.5,
            level: 0.8,
          ),
        ),
        _fx(
          't2',
          TrackEffectType.drive,
          placement: FxPlacement.pre,
          enabled: false,
        ),
        _fx('t3', TrackEffectType.reverb),
      ],
    ),
    const Track(channel: 1, lanes: [Lane(inputChannel: 2, outputMask: 0xC)]),
  ],
  laneCounts: const {0: 2},
  laneInputs: const {(0, 0): 0, (0, 1): 1, (1, 0): 2},
  outputChains: {
    0: FxChainEnvelope(entries: [_fx('o1', TrackEffectType.reverb)]),
  },
  allTracksChain: FxChainEnvelope(
    entries: [
      _fx('a1', TrackEffectType.echo),
      _fx('a2', TrackEffectType.filter, enabled: false),
    ],
  ),
  status: const EngineStatus(
    isConnected: true,
    devicePresent: true,
    deviceName: 'Scarlett 18i20',
    inputChannels: 4,
    outputChannels: 4,
  ),
  outputBusCount: 2,
);

/// A small catalogue of the real shape: a family whose preset names three
/// modules, and one whose preset names one.
const _catalogue = FxCatalogue(
  families: [
    FxFamily(
      name: "Ed's Rack",
      slug: 'edsguitar',
      presets: [
        FxPreset(
          family: "Ed's Rack",
          name: 'Acoustic Rhythm 1',
          id: 'ed53e7b8',
          type: 0,
          params: {
            'Compressor': 1,
            'Comp Ratio': 0.75,
            'Delay': 0,
            'Del Time': 0.42,
            'Del Feedback': 0.35,
            'Del Mix': 0.25,
            'Reverb': 1,
            'Rev Length': 0.36,
            'Rev Mix': 0.05,
          },
        ),
      ],
    ),
    FxFamily(
      name: 'Rhythmic Rack',
      slug: 'rhythmic',
      presets: [
        FxPreset(
          family: 'Rhythmic Rack',
          name: 'Quarter Pump',
          id: 'rh-1',
          type: 6,
          params: {'Pumper': 1, 'Pumper Depth': 0.8},
        ),
        // Its pumper off and its delay on: the opposite mix to Acoustic
        // Rhythm 1's, so a rule that kept only one polarity fails one of them.
        FxPreset(
          family: 'Rhythmic Rack',
          name: 'Pump and Echo',
          id: 'rh-2',
          type: 6,
          params: {
            'Pumper': 0,
            'Pumper Depth': 0.8,
            'Delay': 1,
            'Del Time': 0.3,
          },
        ),
      ],
    ),
  ],
);

void main() {
  setUpAll(() {
    registerFallbackValue(const LooperInputPanChanged(0, pan: 0));
    registerFallbackValue(MonitorMode.off);
    registerFallbackValue(const FxAddress(stage: FxStage.track));
    registerFallbackValue(<String>{});
    registerFallbackValue(<FxAddress, List<TrackEffect>>{});
  });

  late _MockLooperBloc bloc;
  late _MockLooperRepository repository;
  late _MockControlCubit control;
  late SettingsRepository settings;
  late NoticesCubit notices;
  late NoticeLog said;
  late StreamController<int> monitorChanges;
  late StreamController<int> monitorParams;
  late PluginCatalog catalog;
  late FxPresetsCubit presets;
  late List<TrackEffect> monitorEntries;

  setUp(() {
    notices = NoticesCubit();
    said = NoticeLog(notices);
    addTearDown(() async {
      await said.close();
      await notices.close();
    });
    resetSegnoNavigatorForTest();
    catalog = PluginCatalog(
      engine: FakeAudioEngine(),
      appVersion: 'test',
      pollInterval: const Duration(milliseconds: 1),
      statFile: (path) => (mtimeMs: 1, sizeBytes: 1),
    );
    addTearDown(catalog.dispose);
    bloc = _MockLooperBloc();
    when(() => bloc.isClosed).thenReturn(false);
    when(() => bloc.hasMixGeneration(any())).thenReturn(true);
    when(() => bloc.add(any())).thenAnswer((invocation) {
      final event = invocation.positionalArguments.single as LooperEvent;
      switch (event) {
        case LooperLaneEffectsChanged(:final receipt?):
        case LooperBusEffectsChanged(:final receipt?):
        case LooperAllTracksEffectsChanged(:final receipt?):
        case LooperLaneEffectsAppended(:final receipt?):
        case LooperBusEffectsAppended(:final receipt?):
        case LooperAllTracksEffectsAppended(:final receipt?):
          receipt.complete(true);
        default:
          break;
      }
    });
    repository = _MockLooperRepository();
    monitorEntries = [
      _fx('m1', TrackEffectType.delay, placement: FxPlacement.pre),
      _fx('m2', TrackEffectType.reverb),
    ];
    when(() => repository.clickModeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.clickVolumeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.clickModeCaptureLocked).thenReturn(false);
    when(() => repository.clickModeSettled).thenReturn(true);
    // These pages do not initialize or edit recording-start preferences. The
    // repository still exposes its coherent, stopped native-safe pair.
    when(() => repository.recordStartSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.recordStartSettingsSettled).thenReturn(true);
    when(() => repository.recordStartRecoveryRequired).thenReturn(false);
    when(() => repository.recordStartCaptureLocked).thenReturn(false);
    when(() => repository.recordStartSettings)
        .thenReturn((countInBars: 0, soundStart: false));
    when(() => repository.recordStartRestartIntent)
        .thenReturn((countInBars: 0, soundStart: false));
    settings = SettingsRepository(store: FakeKeyValueStore());
    monitorChanges = StreamController<int>.broadcast();
    monitorParams = StreamController<int>.broadcast();
    addTearDown(monitorChanges.close);
    addTearDown(monitorParams.close);
    when(() => repository.looperState)
        .thenAnswer((_) => const Stream<LooperState>.empty());
    when(() => repository.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => repository.state).thenReturn(_rig);
    when(() => repository.sessionRevision).thenReturn(0);
    when(() => repository.mixGeneration).thenReturn(0);
    when(() => repository.fxRoomNs).thenReturn(1 << 40);
    when(() => repository.fxChainHeld(any())).thenReturn(false);
    when(() => repository.fxHeldChainFits(any())).thenReturn(true);
    registerFallbackValue(<FxAddress, bool>{});
    when(
      () => repository.fxGrowthNs(
        any(),
        chainSwitches: any(named: 'chainSwitches'),
      ),
    ).thenAnswer(
      (call) => fxChainCostNs(
        (call.positionalArguments[0] as Map<FxAddress, List<TrackEffect>>)
            .values
            .expand((chain) => chain),
      ),
    );
    when(() => repository.inputSetup).thenReturn(const InputSetup.empty());
    when(() => repository.laneCount(any())).thenReturn(1);
    when(() => repository.fxRecipesSettled).thenReturn(true);
    when(() => repository.fxReplayConfirmed).thenAnswer(
      (_) => const Stream<({int mixGeneration, int sessionRevision})>.empty(),
    );
    when(
      () => repository.settleFxRecipes(
        waitForCallback: any(named: 'waitForCallback'),
        cancelled: any(named: 'cancelled'),
      ),
    ).thenAnswer((_) async => EngineResult.ok);
    when(() => repository.monitorEffects(any()))
        .thenAnswer((_) => monitorEntries);
    when(() => repository.monitorChainEnabled(any())).thenReturn(true);
    when(
      () => repository.setMonitorEffects(
        input: any(named: 'input'),
        effects: any(named: 'effects'),
      ),
    ).thenReturn(EngineResult.ok);
    when(() => repository.monitorChanges)
        .thenAnswer((_) => monitorChanges.stream);
    when(() => repository.monitorParamChanges)
        .thenAnswer((_) => monitorParams.stream);
    when(() => repository.pluginCatalog).thenReturn(catalog);
    when(
      () => repository.allMonitors(),
    ).thenAnswer((_) => {0: InputMonitor(input: 0, effects: monitorEntries)});
    when(() => repository.monitorMode(any())).thenReturn(MonitorMode.off);
    when(() => repository.monitorOutput(any())).thenReturn(0x3);
    when(() => repository.monitorVolume(any())).thenReturn(1);
    when(() => repository.monitorMuted(any())).thenReturn(false);
    when(
      () => repository.setMonitorEffectEnabled(
        input: any(named: 'input'),
        index: any(named: 'index'),
        enabled: any(named: 'enabled'),
      ),
    ).thenReturn(EngineResult.ok);
  });

  Future<void> pump(
    WidgetTester tester, {
    required FxDestination destination,
    LooperState? state,
    FxCatalogue? catalogue,
    Stream<LooperState>? updates,
    ControlState controlState = const ControlState(),
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final rig = state ?? _rig;
    when(() => repository.laneCount(any())).thenAnswer(
      (call) => rig.laneCounts[call.positionalArguments.single as int] ?? 1,
    );
    final ownUpdates = StreamController<LooperState>.broadcast();
    addTearDown(ownUpdates.close);
    final trackEntries = <int, List<TrackEffect>>{
      for (var channel = 0; channel < rig.tracks.length; channel++)
        channel: rig.tracks[channel].effects,
    };
    final laneEntries = <(int, int), List<TrackEffect>>{
      for (var channel = 0; channel < rig.tracks.length; channel++)
        for (var lane = 0; lane < rig.tracks[channel].lanes.length; lane++)
          (channel, lane): rig.tracks[channel].lanes[lane].effects,
    };
    final outputEntries = <int, List<TrackEffect>>{
      for (final entry in rig.outputChains.entries)
        entry.key: entry.value.entries,
    };
    var allEntries = rig.allTracksChain.entries;
    void publish() {
      if (updates != null) return;
      ownUpdates.add(
        LooperState(
          tracks: [
            for (var channel = 0; channel < rig.tracks.length; channel++)
              Track(
                channel: channel,
                state: rig.tracks[channel].state,
                lengthFrames: rig.tracks[channel].lengthFrames,
                muted: rig.tracks[channel].muted,
                lanes: [
                  for (
                    var lane = 0;
                    lane < rig.tracks[channel].lanes.length;
                    lane++
                  )
                    Lane(
                      inputChannel:
                          rig.tracks[channel].lanes[lane].inputChannel,
                      lengthFrames:
                          rig.tracks[channel].lanes[lane].lengthFrames,
                      recordedInput:
                          rig.tracks[channel].lanes[lane].recordedInput,
                      effects: laneEntries[(channel, lane)] ?? const [],
                    ),
                ],
                effects: trackEntries[channel] ?? const [],
              ),
          ],
          status: rig.status,
          outputBusCount: rig.outputBusCount,
          laneInputs: rig.laneInputs,
          laneCounts: rig.laneCounts,
          liveSources: rig.liveSources,
          outputChains: {
            for (final entry in outputEntries.entries)
              entry.key: FxChainEnvelope(entries: entry.value),
          },
          allTracksChain: FxChainEnvelope(entries: allEntries),
        ),
      );
    }

    when(() => repository.allTrackChains()).thenAnswer(
      (_) => {
        for (final entry in trackEntries.entries)
          entry.key: FxChainEnvelope(entries: entry.value),
      },
    );
    when(() => repository.trackEffects(any())).thenAnswer(
      (call) =>
          trackEntries[call.positionalArguments.single as int] ?? const [],
    );
    when(() => repository.trackChainEnabled(any())).thenReturn(true);
    when(() => repository.allLaneChains()).thenAnswer(
      (_) => {
        for (final entry in laneEntries.entries)
          entry.key: FxChainEnvelope(entries: entry.value),
      },
    );
    when(() => repository.laneEffects(any(), any())).thenAnswer((call) {
      final channel = call.positionalArguments[0] as int;
      final lane = call.positionalArguments[1] as int;
      return laneEntries[(channel, lane)] ?? const [];
    });
    when(() => repository.laneChainEnabled(any(), any())).thenReturn(true);
    when(() => repository.laneChainInheritedFrom(any(), any()))
        .thenReturn(const []);
    when(() => repository.outputEffects(any())).thenAnswer(
      (call) =>
          outputEntries[call.positionalArguments.single as int] ?? const [],
    );
    when(() => repository.outputChainEnabled(any())).thenReturn(true);
    when(() => repository.allTracksEffects).thenAnswer((_) => allEntries);
    when(() => repository.allTracksChainEnabled).thenReturn(true);
    when(
      () => repository.setTrackEffects(
        channel: any(named: 'channel'),
        effects: any(named: 'effects'),
      ),
    ).thenAnswer((call) {
      trackEntries[call.namedArguments[#channel]! as int] =
          call.namedArguments[#effects]! as List<TrackEffect>;
      publish();
      return EngineResult.ok;
    });
    when(
      () => repository.setLaneEffects(
        channel: any(named: 'channel'),
        lane: any(named: 'lane'),
        effects: any(named: 'effects'),
      ),
    ).thenAnswer((call) {
      laneEntries[(
            call.namedArguments[#channel]! as int,
            call.namedArguments[#lane]! as int,
          )] =
          call.namedArguments[#effects]! as List<TrackEffect>;
      publish();
      return EngineResult.ok;
    });
    when(
      () => repository.setOutputEffects(
        bus: any(named: 'bus'),
        effects: any(named: 'effects'),
      ),
    ).thenAnswer((call) {
      outputEntries[call.namedArguments[#bus]! as int] =
          call.namedArguments[#effects]! as List<TrackEffect>;
      publish();
      return EngineResult.ok;
    });
    when(() => repository.setAllTracksEffects(effects: any(named: 'effects')))
        .thenAnswer((call) {
          allEntries = call.namedArguments[#effects]! as List<TrackEffect>;
          publish();
          return EngineResult.ok;
        });
    when(
      () => repository.setMonitorEffects(
        input: 0,
        effects: any(named: 'effects'),
      ),
    ).thenAnswer((call) {
      monitorEntries = call.namedArguments[#effects]! as List<TrackEffect>;
      monitorChanges.add(0);
      return EngineResult.ok;
    });
    when(
      () => repository.setTrackEffectEnabled(
        channel: 0,
        index: any(named: 'index'),
        enabled: any(named: 'enabled'),
      ),
    ).thenAnswer((call) {
      final index = call.namedArguments[#index]! as int;
      final enabled = call.namedArguments[#enabled]! as bool;
      trackEntries[0] = List<TrackEffect>.of(trackEntries[0]!)
        ..[index] = (trackEntries[0]![index] as BuiltInEffect).copyWith(
          enabled: enabled,
        );
      publish();
      return EngineResult.ok;
    });
    when(
      () => repository.setRackEnabled(
        address: const FxAddress(stage: FxStage.track),
        rackId: any(named: 'rackId'),
        enabled: any(named: 'enabled'),
      ),
    ).thenAnswer((call) {
      final next = fxWithRackEnabled(
        trackEntries[0]!,
        call.namedArguments[#rackId]! as String,
        enabled: call.namedArguments[#enabled]! as bool,
      );
      if (next == null) return EngineResult.invalid;
      trackEntries[0] = next;
      publish();
      return EngineResult.ok;
    });
    when(
      () => repository.setOutputEffectEnabled(
        bus: 0,
        index: any(named: 'index'),
        enabled: any(named: 'enabled'),
      ),
    ).thenAnswer((call) {
      final index = call.namedArguments[#index]! as int;
      final enabled = call.namedArguments[#enabled]! as bool;
      outputEntries[0] = List<TrackEffect>.of(outputEntries[0]!)
        ..[index] = (outputEntries[0]![index] as BuiltInEffect).copyWith(
          enabled: enabled,
        );
      publish();
      return EngineResult.ok;
    });
    when(
      () => repository.setAllTracksEffectEnabled(
        index: any(named: 'index'),
        enabled: any(named: 'enabled'),
      ),
    ).thenAnswer((call) {
      final index = call.namedArguments[#index]! as int;
      final enabled = call.namedArguments[#enabled]! as bool;
      allEntries = List<TrackEffect>.of(allEntries)
        ..[index] = (allEntries[index] as BuiltInEffect).copyWith(
          enabled: enabled,
        );
      publish();
      return EngineResult.ok;
    });
    when(() => bloc.state).thenReturn(rig);
    whenListen(bloc, updates ?? ownUpdates.stream, initialState: rig);
    final inputs = InputsCubit(repository: repository, settings: settings);
    final outputs = OutputsCubit(repository: repository, settings: settings);
    final fxPersistence = FxChainPersistence(looper: repository);
    final monitors = MonitorCubit(
      fxPersistence: fxPersistence,
      repository: repository,
      settings: settings,
      mixSettings: testMixSettings(repository, settings: settings),
    )..projectFromRepository();
    // The page reads monitor state after the repository is authoritative.
    final tracks = TracksCubit(settings: settings);
    presets = FxPresetsCubit(settings: settings);
    await presets.load();
    for (final cubit in <BlocBase<Object?>>[
      inputs,
      outputs,
      monitors,
      tracks,
      presets,
    ]) {
      addTearDown(() => unawaited(cubit.close()));
    }
    await inputs.rename(0, 'Acoustic guitar');
    await inputs.rename(1, 'Lead vocal microphone');
    await inputs.rename(2, 'Keyboard left');
    await outputs.rename(0, 'Main output');
    await outputs.rename(1, 'Monitor output');
    await tracks.rename(0, 'drums');
    control = _MockControlCubit();
    when(() => control.state).thenReturn(controlState);
    when(
      () => control.removeFxAssignments(
        any(),
        any(),
        rackIds: any(named: 'rackIds'),
      ),
    ).thenAnswer((_) async => true);

    await tester.pumpWidget(
      // Saving a preset confirms in the top bar, through the app's notice
      // centre.
      BlocProvider<NoticesCubit>.value(
        value: notices,
        // Above the navigator, as the app mounts them, so a route the page
        // pushes (the pedal assignments) reads the same providers.
        child: MultiRepositoryProvider(
          providers: [
            RepositoryProvider<LooperRepository>.value(value: repository),
            RepositoryProvider<SettingsRepository>.value(value: settings),
            RepositoryProvider<FxChainPersistence>.value(value: fxPersistence),
          ],
          child: MultiBlocProvider(
            providers: [
              BlocProvider<LooperBloc>.value(value: bloc),
              BlocProvider.value(value: inputs),
              BlocProvider.value(value: outputs),
              BlocProvider.value(value: monitors),
              BlocProvider.value(value: tracks),
              BlocProvider.value(value: presets),
              BlocProvider<ControlCubit>.value(value: control),
              // Read before the page opens, as openFx waits for it.
              BlocProvider(
                lazy: false,
                create: (_) => FxCatalogueCubit(
                  repository: TestFxCatalogue(loaded: catalogue ?? _catalogue),
                  log: silentLog,
                )..load(),
              ),
            ],
            child: MaterialApp(
              navigatorKey: segnoNavigatorKey,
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
              home: FxPage(initial: destination),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // The real seeding path for a monitor chain: the repository announces the
    // input changed and the cubit re-reads it, which is how a chain reaches
    // the console when it did not come from this cubit's own write.
    monitorChanges.add(0);
    await tester.pumpAndSettle();
  }

  // Any Localizations context, because the library route covers the page and
  // half these checks read strings while it is up.
  AppLocalizations l10nOf(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(Navigator).first));

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  List<TrackEffect> lastTrackWrite() =>
      verify(
            () => repository.setTrackEffects(
              channel: 0,
              effects: captureAny(named: 'effects'),
            ),
          ).captured.last
          as List<TrackEffect>;

  testWidgets('Pedal assignments opens the pedal assignments page', (
    tester,
  ) async {
    await pump(tester, destination: const FxDestination.recordedTrack(0));
    await tapKey(tester, 'fx_pedal_assignments');

    final page = find.byType(FxPedalAssignmentsPage);
    expect(page, findsOneWidget);
    expect(
      ModalRoute.of(tester.element(page))!.settings.name,
      segnoFxPedalAssignmentsRouteName,
    );
    expect(find.text(l10nOf(tester).fxPedalAssignmentsCrumb), findsOneWidget);
    expect(find.byKey(const Key('fx_pedal_assignments_body')), findsOneWidget);
  });

  group('the Sound type row', () {
    testWidgets('live input explains Mixer mute without changing Hear live', (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.liveInput(0));
      final monitors = tester.element(find.byType(FxPage)).read<MonitorCubit>();
      when(repository.allMonitors).thenReturn({
        0: const InputMonitor(input: 0, mode: MonitorMode.on, muted: true),
      });
      when(() => repository.monitorMode(0)).thenReturn(MonitorMode.on);
      when(() => repository.monitorMuted(0)).thenReturn(true);
      monitors.projectFromRepository();
      await tester.pumpAndSettle();
      expect(monitors.state.forInput(0).muted, isTrue);
      expect(find.text('Muted in Mixer').hitTestable(), findsOneWidget);
      expect(
        tester
            .widget<LoopChoiceButton>(find.byKey(const Key('fx_hear_on')))
            .selected,
        isTrue,
      );
      await tapKey(tester, 'fx_kind_output');
      expect(find.text('Muted in Mixer'), findsNothing);
      await tapKey(tester, 'fx_kind_liveInput');
      expect(find.text('Muted in Mixer').hitTestable(), findsOneWidget);
      when(repository.allMonitors)
          .thenReturn({0: const InputMonitor(input: 0, mode: MonitorMode.on)});
      when(() => repository.monitorMuted(0)).thenReturn(false);
      monitors.projectFromRepository();
      await tester.pumpAndSettle();
      expect(find.text('Muted in Mixer'), findsNothing);
      expect(monitors.state.forInput(0).mode, MonitorMode.on);
      expect(tester.takeException(), isNull);
    });

    testWidgets('picks which strip is showing', (tester) async {
      await pump(tester, destination: const FxDestination.liveInput(0));

      expect(find.byKey(const Key('fx_input_strip')), findsOneWidget);
      expect(find.byKey(const Key('fx_track_strip')), findsNothing);

      await tapKey(tester, 'fx_kind_recordedTrack');

      expect(find.byKey(const Key('fx_track_strip')), findsOneWidget);
      expect(find.byKey(const Key('fx_input_strip')), findsNothing);

      await tapKey(tester, 'fx_kind_output');

      expect(find.byKey(const Key('fx_output_strip')), findsOneWidget);
    });

    testWidgets('lists each instrument after the jacks, with "Instrument" '
        'where a jack shows its number (#1197)', (tester) async {
      const keys = LiveSource.instrument(
        slot: 0,
        instrument: 'keys',
        name: 'Electric keys',
      );
      const pad = LiveSource.removedInstrument(slot: 1, name: 'Old pad');
      await pump(
        tester,
        destination: const FxDestination.liveInput(0),
        state: LooperState(
          tracks: _rig.tracks,
          status: _rig.status,
          outputBusCount: _rig.outputBusCount,
          liveSources: const [keys, pad],
        ),
      );
      final card = find.byKey(Key('fx_input_card_${keys.source}'));
      expect(card, findsOneWidget);
      // A removed instrument has no live chain.
      expect(find.byKey(Key('fx_input_card_${pad.source}')), findsNothing);
      final drawn = tester.widget<RoutingSourceCard>(card);
      expect(drawn.ordinal, l10nOf(tester).routingInstrumentLabel);
      expect(drawn.name, 'Electric keys');

      await tapKey(tester, 'fx_input_card_${keys.source}');
      expect(tester.widget<RoutingSourceCard>(card).selected, isTrue);
    });

    testWidgets('with no device open the strip leaves the instruments out, '
        'as Output routing does (#1197)', (tester) async {
      const keys = LiveSource.instrument(
        slot: 0,
        instrument: 'keys',
        name: 'Electric keys',
      );
      await pump(
        tester,
        destination: const FxDestination.liveInput(0),
        state: LooperState(
          tracks: _rig.tracks,
          status: const EngineStatus(inputChannels: 2),
          outputBusCount: _rig.outputBusCount,
          liveSources: const [keys],
        ),
      );
      expect(find.byKey(const Key('fx_input_card_0')), findsOneWidget);
      expect(find.byKey(Key('fx_input_card_${keys.source}')), findsNothing);
    });

    testWidgets('the selected instrument keeps its card when the device goes, '
        'so the strip names the chain on screen (#1197)', (tester) async {
      const keys = LiveSource.instrument(
        slot: 0,
        instrument: 'keys',
        name: 'Electric keys',
      );
      const kit = LiveSource.instrument(
        slot: 1,
        instrument: 'kit',
        name: 'Kit',
      );
      await pump(
        tester,
        destination: FxDestination.liveInput(keys.source),
        state: LooperState(
          tracks: _rig.tracks,
          status: const EngineStatus(inputChannels: 2),
          outputBusCount: _rig.outputBusCount,
          liveSources: const [keys, kit],
        ),
      );
      final card = find.byKey(Key('fx_input_card_${keys.source}'));
      expect(card, findsOneWidget);
      expect(tester.widget<RoutingSourceCard>(card).selected, isTrue);
      expect(tester.widget<RoutingSourceCard>(card).name, 'Electric keys');
      // Only the selected one stays: the others follow the device.
      expect(find.byKey(Key('fx_input_card_${kit.source}')), findsNothing);
    });

    testWidgets('with no instrument the strip is the jacks alone', (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.liveInput(0));
      expect(
        find.byKey(const Key('fx_input_card_$kInstrumentSourceBase')),
        findsNothing,
      );
      expect(find.text(l10nOf(tester).routingInstrumentLabel), findsNothing);
    });

    testWidgets('each strip keeps its own place across a switch', (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.liveInput(0));

      await tapKey(tester, 'fx_input_card_2');
      await tapKey(tester, 'fx_kind_output');
      await tapKey(tester, 'fx_kind_liveInput');

      // Not back to the first input: a context switch restores the strip,
      // it does not reset it.
      expect(
        tester
            .widget<RoutingSourceCard>(find.byKey(const Key('fx_input_card_2')))
            .selected,
        isTrue,
      );
    });
  });

  group('the Recorded tracks strip', () {
    testWidgets('lists the tracks and puts All tracks beside the last one', (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));

      expect(find.byKey(const Key('fx_track_card_0')), findsOneWidget);
      expect(find.byKey(const Key('fx_track_card_1')), findsOneWidget);
      expect(find.byKey(const Key('fx_all_tracks')), findsOneWidget);
      // In the SAME strip, not a fourth Sound type of its own.
      expect(find.byKey(const Key('fx_track_strip')), findsOneWidget);
    });

    testWidgets("a single effect's card names the switch assigned to it "
        '(#1757)', (tester) async {
      await pump(
        tester,
        destination: const FxDestination.recordedTrack(0),
        controlState: ControlState(
          globalBindings: PedalBindingSet([
            PedalBinding(
              key: const PedalBindingKey(button: PedalButton.track2, bank: 0),
              target: const FxSlotTarget(
                address: FxAddress(stage: FxStage.track),
                slotId: 't3',
              ).canonicalString(),
            ),
          ]),
        ),
      );

      final card = find.byKey(const Key('fx_card_t3'));
      expect(
        find.descendant(
          of: card,
          matching: find.text(l10nOf(tester).controlTrackSwitchName(2)),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: card,
          matching: find.text(l10nOf(tester).fxUnassigned),
        ),
        findsNothing,
      );
    });

    testWidgets('a rack card names the switch bound to the rack (#1760)', (
      tester,
    ) async {
      await pump(
        tester,
        destination: const FxDestination.recordedTrack(0),
        state: _rackRig,
        controlState: ControlState(
          globalBindings: PedalBindingSet([
            PedalBinding(
              key: const PedalBindingKey(button: PedalButton.track4, bank: 0),
              target: const FxRackTarget(
                address: FxAddress(stage: FxStage.track),
                rackId: 'R1',
              ).canonicalString(),
            ),
          ]),
        ),
      );

      final l10n = l10nOf(tester);
      final card = find.byKey(const Key('fx_card_R1'));
      for (final text in [
        l10n.controlTrackSwitchName(4),
        l10n.fxModuleCount(3),
      ]) {
        expect(
          find.descendant(of: card, matching: find.text(text)),
          findsOneWidget,
        );
      }
    });

    testWidgets('All tracks has no part picker and no placement tag — its '
        'stage is fixed after the recorded mix', (tester) async {
      await pump(tester, destination: const FxDestination.allTracks());

      expect(find.byKey(const Key('fx_part_picker')), findsNothing);
      expect(find.text(l10nOf(tester).fxPlacementPre), findsNothing);
      expect(find.text(l10nOf(tester).fxPlacementPost), findsNothing);
      // And it is the All tracks chain that is showing, not a track's: its
      // single card carries the effect's name for a screen reader (#1754).
      final name = l10nOf(tester).effectEcho;
      expect(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == name,
        ),
        findsOneWidget,
      );
    });

    group('the part picker lists the inputs the track records', () {
      /// The track [lanes] on channel 0, recorded or not, set to record
      /// [inputs] lane by lane.
      LooperState rigWith(List<Lane> lanes, List<int> inputs) => LooperState(
        tracks: [Track(state: TrackState.playing, lanes: lanes)],
        laneCounts: {0: inputs.length},
        laneInputs: {
          for (final (lane, input) in inputs.indexed) (0, lane): input,
        },
        status: _rig.status,
        outputBusCount: _rig.outputBusCount,
      );

      Future<List<String>> parts(WidgetTester tester) async {
        await tapKey(tester, 'fx_part_picker');
        final labels = [
          for (var lane = 0; lane < 8; lane++)
            if (find.byKey(Key('fx_part_$lane')).evaluate().isNotEmpty)
              tester
                  .widget<Text>(
                    find
                        .descendant(
                          of: find.byKey(Key('fx_part_$lane')),
                          matching: find.byType(Text),
                        )
                        .first,
                  )
                  .data!,
        ];
        expect(find.byKey(const Key('fx_part_whole')), findsWidgets);
        return labels;
      }

      testWidgets('an empty track lists both of its inputs', (tester) async {
        await pump(
          tester,
          destination: const FxDestination.recordedTrack(0),
          state: rigWith(
            const [Lane(inputChannel: 0), Lane(inputChannel: 1)],
            [0, 1],
          ),
        );
        expect(await parts(tester), [
          'Acoustic guitar',
          'Lead vocal microphone',
        ]);
      });

      testWidgets('a recorded track lists both of its inputs', (tester) async {
        await pump(
          tester,
          destination: const FxDestination.recordedTrack(0),
          state: rigWith(
            const [
              Lane(inputChannel: 0, lengthFrames: 48000),
              Lane(inputChannel: 1, lengthFrames: 48000),
            ],
            [0, 1],
          ),
        );
        expect(await parts(tester), [
          'Acoustic guitar',
          'Lead vocal microphone',
        ]);
      });

      testWidgets('a lane taken off the track keeps its row while it holds '
          'audio, and drops it once empty', (tester) async {
        await pump(
          tester,
          destination: const FxDestination.recordedTrack(0),
          state: rigWith(
            const [
              Lane(inputChannel: 0, lengthFrames: 48000),
              Lane(lengthFrames: 48000),
              Lane(),
            ],
            [0, -1, -1],
          ),
        );
        expect(await parts(tester), [
          'Acoustic guitar',
          l10nOf(tester).fxPartOrdinal(2),
        ]);
      });

      testWidgets('an empty lane taken off the track is dropped even while '
          'the engine still reports its input', (tester) async {
        await pump(
          tester,
          destination: const FxDestination.recordedTrack(0),
          state: rigWith(
            const [Lane(inputChannel: 0), Lane(inputChannel: 1)],
            [0, -1],
          ),
        );
        expect(await parts(tester), ['Acoustic guitar']);
      });

      testWidgets('the part being edited keeps its row and its input name', (
        tester,
      ) async {
        await pump(
          tester,
          destination: FxDestination.recordedTrack(
            0,
            part: FxTrackPart.part(1),
          ),
          state: rigWith(
            const [Lane(inputChannel: 0), Lane(inputChannel: 1)],
            [0, -1],
          ),
        );
        expect(await parts(tester), [
          'Acoustic guitar',
          'Lead vocal microphone',
        ]);
      });

      testWidgets('a recorded part keeps the name of the input it was '
          'captured from after the lane input changes', (tester) async {
        await pump(
          tester,
          destination: const FxDestination.recordedTrack(0),
          state: rigWith(
            const [
              Lane(inputChannel: 2, lengthFrames: 48000, recordedInput: 0),
              Lane(inputChannel: 1),
            ],
            [2, 1],
          ),
        );
        expect(await parts(tester), [
          'Acoustic guitar',
          'Lead vocal microphone',
        ]);
      });

      testWidgets('two parts on one input say which part they are', (
        tester,
      ) async {
        await pump(
          tester,
          destination: const FxDestination.recordedTrack(0),
          state: rigWith(
            const [
              Lane(inputChannel: 1, lengthFrames: 48000, recordedInput: 0),
              Lane(),
            ],
            [1, 0],
          ),
        );
        final l10n = l10nOf(tester);
        expect(await parts(tester), [
          l10n.fxPartNamedOrdinal('Acoustic guitar', 1),
          l10n.fxPartNamedOrdinal('Acoustic guitar', 2),
        ]);
      });

      testWidgets('a single-input track lists that input only', (tester) async {
        await pump(
          tester,
          destination: const FxDestination.recordedTrack(0),
          state: rigWith(const [Lane(inputChannel: 2)], [2]),
        );
        expect(await parts(tester), ['Keyboard left']);
      });

      testWidgets('a part recorded from an instrument names it, and a '
          'removed one as removed (#1197)', (tester) async {
        const keys = LiveSource.instrument(
          slot: 0,
          instrument: 'keys',
          name: 'Electric keys',
        );
        const pad = LiveSource.removedInstrument(slot: 1, name: 'Old pad');
        final rig = rigWith(
          [
            Lane(inputChannel: keys.source, lengthFrames: 48000),
            Lane(inputChannel: pad.source, lengthFrames: 48000),
          ],
          [keys.source, pad.source],
        );
        await pump(
          tester,
          destination: const FxDestination.recordedTrack(0),
          state: LooperState(
            tracks: rig.tracks,
            laneCounts: rig.laneCounts,
            laneInputs: rig.laneInputs,
            status: rig.status,
            outputBusCount: rig.outputBusCount,
            liveSources: const [keys, pad],
          ),
        );
        expect(await parts(tester), [
          'Electric keys',
          l10nOf(tester).routingRemovedInstrument('Old pad'),
        ]);
      });
    });

    testWidgets('switching tracks returns the part picker to Whole track', (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_part_picker');
      await tester.tap(find.text('Acoustic guitar').last);
      await tester.pumpAndSettle();
      expect(find.text(l10nOf(tester).fxWholeTrack), findsNothing);

      await tapKey(tester, 'fx_track_card_1');

      // A part index names a lane of the track it was chosen on, so carrying
      // it across would open a stranger's part.
      expect(find.text(l10nOf(tester).fxWholeTrack), findsOneWidget);
    });
  });

  group('the chain', () {
    testWidgets('draws a cable between consecutive effects and a break where '
        'the Pre run ends', (tester) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));

      // Three entries: Pre, Pre, Post. One cable between the two Pre cards,
      // and NO cable across the stage break — the loop player is in there.
      expect(find.byKey(const Key('fx_cable_1')), findsOneWidget);
      expect(find.byKey(const Key('fx_cable_2')), findsNothing);
    });

    testWidgets('an output chain carries no placement tag, and a track chain '
        'does', (tester) async {
      await pump(tester, destination: const FxDestination.output(0));
      expect(find.text(l10nOf(tester).fxPlacementPost), findsNothing);

      await tapKey(tester, 'fx_kind_recordedTrack');
      expect(find.text(l10nOf(tester).fxPlacementPost), findsOneWidget);
      expect(find.text(l10nOf(tester).fxPlacementPre), findsNWidgets(2));
    });

    testWidgets('the chain starts under the title and keeps the five-card '
        'width (#1590 SET-4)', (tester) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      final strip = tester.getRect(find.byType(FxChainStrip));
      expect(
        strip.left,
        tester.getTopLeft(find.byKey(const Key('loop_settings_title'))).dx,
      );
      expect(tester.getRect(find.byKey(const Key('fx_card_t1'))).left, 32);
      // Five 352 cards and four 24 gaps fill it exactly.
      expect(strip.width, 5 * 352 + 4 * 24);
    });

    testWidgets('the input cards fill the content width under the title '
        '(#1590 SET-1, SET-6)', (tester) async {
      await pump(tester, destination: const FxDestination.liveInput(0));
      var last = 0;
      while (find
          .byKey(Key('fx_input_card_${last + 1}'))
          .evaluate()
          .isNotEmpty) {
        last++;
      }
      final title = tester.getRect(
        find.byKey(const Key('loop_settings_title')),
      );
      expect(title.left, 32);
      expect(
        tester.getRect(find.byKey(const Key('fx_input_card_0'))).left,
        title.left,
      );
      expect(
        tester.getRect(find.byKey(Key('fx_input_card_$last'))).right,
        1920 - 32,
      );
    });

    testWidgets('says so when the destination carries nothing', (tester) async {
      await pump(tester, destination: const FxDestination.recordedTrack(1));

      expect(find.byKey(const Key('fx_chain_empty')), findsOneWidget);
    });
  });

  group('power', () {
    testWidgets("writes to the stage's own owner, not one shared setter", (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_power_t3');
      verify(
        () => repository.setTrackEffectEnabled(
          channel: 0,
          index: 2,
          enabled: false,
        ),
      ).called(1);

      await tapKey(tester, 'fx_all_tracks');
      await tapKey(tester, 'fx_power_a1');
      verify(
        () => repository.setAllTracksEffectEnabled(index: 0, enabled: false),
      ).called(1);

      await tapKey(tester, 'fx_kind_output');
      await tapKey(tester, 'fx_power_o1');
      verify(
        () =>
            repository.setOutputEffectEnabled(bus: 0, index: 0, enabled: false),
      ).called(1);
    });

    testWidgets("a live input's chain is the monitor cubit's, both to read "
        'and to write', (tester) async {
      await pump(tester, destination: const FxDestination.liveInput(0));

      // Read: the two entries the monitor cubit carries, not the projection's.
      final name = l10nOf(tester).effectDelay;
      expect(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == name,
        ),
        findsOneWidget,
      );

      await tapKey(tester, 'fx_power_m1');

      // Write: through the repository the cubit owns, with no bloc event for
      // a stage the bloc does not own.
      verify(
        () => repository.setMonitorEffectEnabled(
          input: 0,
          index: 0,
          enabled: false,
        ),
      ).called(1);
    });
  });

  group('Add effects', () {
    testWidgets('opens the new rack only after its receipt and publication; '
        'one Back lands on the destination', (tester) async {
      final updates = StreamController<LooperState>.broadcast();
      addTearDown(updates.close);
      await pump(
        tester,
        destination: const FxDestination.recordedTrack(0),
        updates: updates.stream,
      );
      final receipt = Completer<EngineResult>();
      when(
        () => repository.settleFxRecipes(
          waitForCallback: true,
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((_) => receipt.future);
      await tapKey(tester, 'fx_add_effects');

      // The destination is stated once, in the header.
      expect(find.text(l10nOf(tester).fxAddTitle), findsOneWidget);
      expect(
        find.byKey(const Key('fx_library_family_edsguitar')),
        findsOneWidget,
      );

      await tapKey(tester, 'fx_library_family_edsguitar');
      await tapKey(tester, 'fx_preset_ed53e7b8');

      final added = lastTrackWrite()
          .skip(_rig.tracks.first.effects.length)
          .toList();
      final id = added.first.rack!.id;
      expect(added.every((effect) => effect.slotId != null), isTrue);
      // Even a projected change cannot navigate until its own callback
      // receipt confirms the recipe. A different rack already on the page
      // must never stand in for the one just chosen.
      updates.add(
        LooperState(
          tracks: [
            Track(
              state: _rig.tracks.first.state,
              lanes: _rig.tracks.first.lanes,
              effects: [..._rig.tracks.first.effects, ...added],
            ),
            _rig.tracks[1],
          ],
          status: _rig.status,
          outputBusCount: 2,
        ),
      );
      await tester.pump();
      expect(find.byType(FxRackEditor), findsNothing);

      receipt.complete(EngineResult.ok);
      await tester.pumpAndSettle();
      expect(find.byType(FxRackEditor), findsOneWidget);
      expect(
        tester.widget<FxRackEditor>(find.byType(FxRackEditor)).group.rack!.id,
        id,
      );
      await tapKey(tester, 'loop_settings_back');
      expect(find.byKey(const Key('fx_track_strip')), findsOneWidget);
    });

    testWidgets('a refused add stays on its destination', (tester) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      when(
        () => repository.settleFxRecipes(
          waitForCallback: true,
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((_) async => EngineResult.invalid);
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'fx_library_family_edsguitar');
      await tapKey(tester, 'fx_preset_ed53e7b8');

      expect(find.byType(FxRackEditor), findsNothing);
      expect(find.byKey(const Key('fx_track_strip')), findsOneWidget);
      verify(
        () => repository.setTrackEffects(
          channel: 0,
          effects: any(named: 'effects'),
        ),
      ).called(1);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('a delayed add cannot cover a newer route', (tester) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      final receipt = Completer<EngineResult>();
      when(
        () => repository.settleFxRecipes(
          waitForCallback: true,
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((_) => receipt.future);
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'fx_library_family_edsguitar');
      await tapKey(tester, 'fx_preset_ed53e7b8');

      expect(lastTrackWrite(), hasLength(_rig.tracks.first.effects.length + 3));
      await tapKey(tester, 'fx_reorder');
      expect(find.byKey(const Key('fx_reorder_done')), findsOneWidget);
      receipt.complete(EngineResult.ok);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('fx_reorder_done')), findsOneWidget);
      expect(find.byType(FxRackEditor), findsNothing);
    });

    testWidgets('a confirmed add from an old engine life never opens', (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      final receipt = Completer<EngineResult>();
      when(
        () => repository.settleFxRecipes(
          waitForCallback: true,
          cancelled: any(named: 'cancelled'),
        ),
      ).thenAnswer((_) => receipt.future);
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'fx_library_family_edsguitar');
      await tapKey(tester, 'fx_preset_ed53e7b8');

      expect(lastTrackWrite(), hasLength(_rig.tracks.first.effects.length + 3));
      when(() => repository.mixGeneration).thenReturn(1);
      receipt.complete(EngineResult.ok);
      await tester.pumpAndSettle();

      expect(find.byType(FxRackEditor), findsNothing);
      expect(find.byKey(const Key('fx_track_strip')), findsOneWidget);
    });

    testWidgets('a stale projected chain cannot append to a new session', (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      // The repository replaced the session before its new projection arrived.
      // The displayed chain still belongs to generation zero.
      when(() => bloc.hasMixGeneration(any())).thenReturn(false);
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'fx_library_family_edsguitar');
      await tapKey(tester, 'fx_preset_ed53e7b8');

      verifyNever(
        () => repository.setTrackEffects(
          channel: 0,
          effects: any(named: 'effects'),
        ),
      );
      expect(find.byKey(const Key('fx_track_strip')), findsOneWidget);
      expect(find.byType(FxRackEditor), findsNothing);
    });

    testWidgets('Back from the library changes nothing', (tester) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'loop_settings_back');

      verifyNever(
        () => repository.setTrackEffects(
          channel: 0,
          effects: any(named: 'effects'),
        ),
      );
    });

    group('Test', () {
      List<String?> track() => [
        for (final fx in repository.trackEffects(0)) fx.slotId,
      ];

      testWidgets('plays a choice and stays in the library; Stop takes it off '
          'again', (tester) async {
        await pump(tester, destination: const FxDestination.recordedTrack(0));
        final before = track();
        await tapKey(tester, 'fx_add_effects');
        await tapKey(tester, 'fx_library_single');
        await tapKey(tester, 'fx_test_reverb');

        expect(track(), hasLength(before.length + 1));
        expect(find.byType(FxLibraryPage), findsOneWidget);
        final l10n = l10nOf(tester);
        final name = l10n.effectTypeLabel(TrackEffectType.reverb);
        expect(find.text(l10n.fxTesting(name)), findsOneWidget);
        expect(find.byKey(const Key('fx_test_silence')), findsNothing);

        // The same button, now Stop.
        await tapKey(tester, 'fx_test_reverb');
        expect(track(), before);
        expect(find.text(l10n.fxTesting(name)), findsNothing);
      });

      testWidgets('choosing the tested row keeps the effect that plays', (
        tester,
      ) async {
        await pump(tester, destination: const FxDestination.recordedTrack(0));
        await tapKey(tester, 'fx_add_effects');
        await tapKey(tester, 'fx_library_family_edsguitar');
        await tapKey(tester, 'fx_test_ed53e7b8');
        final testing = track();
        await tapKey(tester, 'fx_preset_ed53e7b8');

        expect(track(), testing);
        expect(find.byType(FxRackEditor), findsOneWidget);
      });

      testWidgets('Back to the grid ends the test, and so does Stage', (
        tester,
      ) async {
        await pump(tester, destination: const FxDestination.recordedTrack(0));
        final before = track();
        for (final leave in ['loop_settings_back', 'loop_settings_stage']) {
          await tapKey(tester, 'fx_add_effects');
          await tapKey(tester, 'fx_library_single');
          await tapKey(tester, 'fx_test_reverb');
          expect(track(), hasLength(before.length + 1));
          await tapKey(tester, leave);
          expect(track(), before, reason: leave);
          if (leave == 'loop_settings_back') await tapKey(tester, leave);
        }
      });

      testWidgets('inside a rack plays there, and Back puts the rack back', (
        tester,
      ) async {
        await pump(
          tester,
          destination: const FxDestination.recordedTrack(0),
          state: _rackRig,
        );
        final before = repository.trackEffects(0);
        await tapKey(tester, 'fx_card_R1');
        await tapKey(tester, 'fx_rack_add');
        await tapKey(tester, 'fx_library_single');
        await tapKey(tester, 'fx_test_reverb');
        expect(
          repository.trackEffects(0).where((fx) => fx.rack?.id == 'R1'),
          hasLength(4),
        );
        await tapKey(tester, 'loop_settings_back');
        expect(repository.trackEffects(0), before);
      });

      testWidgets('an input says when Hear live is off', (tester) async {
        await pump(tester, destination: const FxDestination.liveInput(0));
        await tapKey(tester, 'fx_add_effects');
        await tapKey(tester, 'fx_library_single');
        expect(find.byKey(const Key('fx_test_silence')), findsNothing);
        await tapKey(tester, 'fx_test_reverb');
        expect(find.text(l10nOf(tester).fxTestHearLiveOff), findsOneWidget);
      });

      testWidgets('a muted track says so', (tester) async {
        await pump(
          tester,
          destination: const FxDestination.recordedTrack(0),
          state: const LooperState(
            tracks: [
              Track(
                state: TrackState.playing,
                lengthFrames: 48000,
                muted: true,
                lanes: [Lane(inputChannel: 0, lengthFrames: 48000)],
              ),
            ],
          ),
        );
        await tapKey(tester, 'fx_add_effects');
        await tapKey(tester, 'fx_library_single');
        await tapKey(tester, 'fx_test_reverb');
        expect(find.text(l10nOf(tester).fxMutedInMixer), findsOneWidget);
      });

      testWidgets('deleting the saved sound being tested stops the test', (
        tester,
      ) async {
        await pump(tester, destination: const FxDestination.recordedTrack(0));
        await presets.save(
          name: 'Mine',
          entries: [_fx('x', TrackEffectType.echo)],
        );
        final before = track();
        await tapKey(tester, 'fx_add_effects');
        await tapKey(tester, 'fx_library_saved');
        final id = presets.state.single.id;
        await tapKey(tester, 'fx_test_$id');
        expect(track(), hasLength(before.length + 1));
        await tapKey(tester, 'fx_saved_delete_$id');
        await tapKey(tester, 'console_confirm_confirm');
        expect(presets.state, isEmpty);
        expect(track(), before);
      });

      testWidgets('is not offered on an empty track or an output', (
        tester,
      ) async {
        for (final destination in const [
          FxDestination.recordedTrack(1),
          FxDestination.output(0),
        ]) {
          await pump(tester, destination: destination);
          await tapKey(tester, 'fx_add_effects');
          await tapKey(tester, 'fx_library_single');
          expect(find.byKey(const Key('fx_single_reverb')), findsOneWidget);
          expect(find.byKey(const Key('fx_test_reverb')), findsNothing);
          await tester.pumpWidget(const SizedBox());
        }
      });
    });

    testWidgets('a rack becomes one entry per module, in one write', (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'fx_library_family_edsguitar');
      await tapKey(tester, 'fx_preset_ed53e7b8');

      final appended = (
        entries: lastTrackWrite()
            .skip(_rig.tracks.first.effects.length)
            .toList(),
      );

      // One write, not one per pedal: a half-built rack must not be heard on
      // the way in.
      expect(appended.entries, hasLength(3));
      expect(appended.entries.map((e) => (e as BuiltInEffect).type), [
        // Ed's Rack's measured order, with Reverb before Delay.
        TrackEffectType.compressor,
        TrackEffectType.roomVerb,
        TrackEffectType.modeDelay,
      ]);
      // The preset's own values reach the parameters they feed.
      final delay = appended.entries[2] as BuiltInEffect;
      expect(delay.params[0], closeTo(0.42, 1e-9));
    });

    testWidgets('every pedal of one rack carries the SAME rack, which is what '
        'makes them one card and one thing to move', (tester) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'fx_library_family_edsguitar');
      await tapKey(tester, 'fx_preset_ed53e7b8');

      final appended = (
        entries: lastTrackWrite()
            .skip(_rig.tracks.first.effects.length)
            .toList(),
      );

      final racks = appended.entries.map((e) => e.rack).toSet();
      expect(racks, hasLength(1));
      expect(racks.single!.name, 'Acoustic Rhythm 1');
      // The family's own artwork slug, not a slug derived from its folder
      // name — the source does not name those the same way.
      expect(racks.single!.art, 'edsguitar');
      // And the catalogue's own name for each pedal, kept whatever this
      // engine could build for it.
      expect(appended.entries.map((e) => e.module), [
        'Compressor',
        'Reverb',
        'Delay',
      ]);
    });

    testWidgets(
      'a single effect belongs to no rack, so it stays its own card',
      (tester) async {
        await pump(tester, destination: const FxDestination.recordedTrack(0));
        await tapKey(tester, 'fx_add_effects');
        await tapKey(tester, 'fx_library_single');
        await tapKey(tester, 'fx_single_reverb');

        final appended = (
          entries: lastTrackWrite()
              .skip(_rig.tracks.first.effects.length)
              .toList(),
        );

        expect(appended.entries.single.rack, isNull);
      },
    );

    testWidgets("an added factory rack keeps the preset's pedal states", (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'fx_library_family_rhythmic');
      await tapKey(tester, 'fx_preset_rh-2');

      final appended = (
        entries: lastTrackWrite()
            .skip(_rig.tracks.first.effects.length)
            .toList(),
      );

      // Pump and Echo leaves its pumper off and engages its delay, and the
      // rack arrives so, as the Looper X loads it.
      expect(
        {for (final e in appended.entries) e.module: e.enabled},
        {'Pumper': false, 'Delay': true},
      );
    });

    testWidgets('a factory rack with some pedals off keeps each pedal as the '
        'preset sets it', (tester) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'fx_library_family_edsguitar');
      await tapKey(tester, 'fx_preset_ed53e7b8');

      final appended = (
        entries: lastTrackWrite()
            .skip(_rig.tracks.first.effects.length)
            .toList(),
      );

      // Acoustic Rhythm 1 engages its compressor and reverb and leaves its
      // delay off.
      expect(
        {for (final e in appended.entries) e.module: e.enabled},
        {'Compressor': true, 'Reverb': true, 'Delay': false},
      );
    });

    testWidgets('a single effect arrives on', (tester) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'fx_library_single');
      await tapKey(tester, 'fx_single_reverb');

      final appended = (
        entries: lastTrackWrite()
            .skip(_rig.tracks.first.effects.length)
            .toList(),
      );

      expect(appended.entries.single.enabled, isTrue);
    });

    testWidgets("an added entry takes the destination's default placement", (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'fx_library_family_rhythmic');
      await tapKey(tester, 'fx_preset_rh-1');

      final appended = (
        entries: lastTrackWrite()
            .skip(_rig.tracks.first.effects.length)
            .toList(),
      );

      // A recorded destination defaults Post.
      expect(appended.entries.single.placement, FxPlacement.post);
    });

    testWidgets("a live input's addition goes through the monitor cubit, not "
        'the bloc', (tester) async {
      await pump(tester, destination: const FxDestination.liveInput(0));
      var confirmed = repository.monitorEffects(0);
      when(
        () => repository.setMonitorEffects(
          input: 0,
          effects: any(named: 'effects'),
        ),
      ).thenAnswer((invocation) {
        confirmed = invocation.namedArguments[#effects]! as List<TrackEffect>;
        monitorChanges.add(0);
        return EngineResult.ok;
      });
      when(() => repository.monitorEffects(0)).thenAnswer((_) => confirmed);
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'fx_library_family_rhythmic');
      await tapKey(tester, 'fx_preset_rh-1');

      final pushed =
          verify(
                () => repository.setMonitorEffects(
                  input: 0,
                  effects: captureAny(named: 'effects'),
                ),
              ).captured.last
              as List<TrackEffect>;

      // Appended to the two the input already carries, and Pre — the live
      // input's default. Found by TYPE rather than by position: the chain is
      // stored Pre-first, so an added Pre entry lands before the input's
      // existing Post one.
      expect(pushed, hasLength(3));
      final added = pushed.firstWhere((e) => e.module == 'Pumper');
      expect(added.placement, FxPlacement.pre);
      expect(find.byType(FxRackEditor), findsOneWidget);
      verifyNever(
        () => repository.setTrackEffects(
          channel: 0,
          effects: any(named: 'effects'),
        ),
      );
    });

    testWidgets('a rack that will not fit is offered and explains itself '
        'rather than half-landing', (tester) async {
      // A track chain with one slot free.
      final full = [
        for (var i = 0; i < kTrackEffectMax - 1; i++)
          _fx('f$i', TrackEffectType.drive),
      ];
      await pump(
        tester,
        destination: const FxDestination.recordedTrack(0),
        state: LooperState(
          tracks: [
            Track(effects: full),
            const Track(channel: 1),
          ],
          status: _rig.status,
          outputBusCount: 2,
        ),
      );
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'fx_library_family_edsguitar');

      // Three modules into one free slot: shown, with the reason.
      expect(
        find.text(l10nOf(tester).fxRackTooLong('Acoustic Rhythm 1', 3, 1)),
        findsOneWidget,
      );
      await tapKey(tester, 'fx_preset_ed53e7b8');
      verifyNever(
        () => repository.setTrackEffects(
          channel: 0,
          effects: any(named: 'effects'),
        ),
      );
    });

    testWidgets('a rack that needs more processing than is left is offered '
        'and explains itself', (tester) async {
      when(() => repository.fxRoomNs).thenReturn(0);
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'fx_library_family_edsguitar');

      expect(
        find.text(l10nOf(tester).fxNoRoom('Acoustic Rhythm 1')),
        findsOneWidget,
      );
      await tapKey(tester, 'fx_preset_ed53e7b8');
      verifyNever(
        () => repository.setTrackEffects(
          channel: 0,
          effects: any(named: 'effects'),
        ),
      );
    });

    testWidgets("the grid starts at the title's left edge (#1590 SET-3)", (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_add_effects');

      final title = tester.getRect(find.text(l10nOf(tester).fxAddTitle).last);
      final first = tester.getRect(find.byKey(const Key('fx_library_saved')));
      expect(first.left, title.left);
      expect(first.left, 32);
      // My presets, Ed's Rack and Single FX fill the first row (#1590 SET-6).
      expect(
        tester.getRect(find.byKey(const Key('fx_library_single'))).right,
        1920 - 32,
      );
    });

    testWidgets('a build with no catalogue says so instead of drawing an '
        'empty grid', (tester) async {
      await pump(
        tester,
        destination: const FxDestination.recordedTrack(0),
        catalogue: FxCatalogue.empty,
      );
      await tapKey(tester, 'fx_add_effects');

      expect(find.byKey(const Key('fx_library_empty')), findsOneWidget);
    });
  });

  group('the effect editor', () {
    testWidgets('opens on the card and shows the effect by name', (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_card_t1');

      expect(find.byType(FxEffectEditor), findsOneWidget);
      // Its own controls, directly: the accepted design removed the generic
      // parameter dialog the earlier study opened from a grid.
      expect(find.byKey(const Key('fx_param_0')), findsOneWidget);
      expect(find.byKey(const Key('fx_param_1')), findsOneWidget);
    });

    testWidgets("draws the effect's own pedal beside its controls (#1730)", (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_card_t1');

      final pedal = find.descendant(
        of: find.byKey(const Key('fx_effect_pedal')),
        matching: find.byType(FxStompPedal),
      );
      expect(pedal, findsOneWidget);
      final face = tester.widget<FxStompPedal>(pedal).face;
      // t1 is a filter, which wears the Low-pass filter's look, its LED on.
      expect(face.spec, kFxStompSpecs['Low-pass filter']);
      expect(face.led, FxStompLed.on);
      expect(
        tester.getRect(pedal).right,
        lessThan(tester.getRect(find.byKey(const Key('fx_param_0'))).left),
      );
    });

    testWidgets("carries the track's Solo too", (tester) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_card_t1');

      await tester.tap(find.byKey(const Key('fx_track_solo')));
      await tester.pump();
      verify(() => bloc.add(const LooperTrackSoloToggled(0))).called(1);
    });

    testWidgets('draws one control per parameter the effect actually has', (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      // Filter has two parameters; reverb has three.
      await tapKey(tester, 'fx_card_t1');
      expect(find.byKey(const Key('fx_param_2')), findsNothing);
      await tapKey(tester, 'loop_settings_back');

      await tapKey(tester, 'fx_card_t3');
      expect(find.byKey(const Key('fx_param_2')), findsOneWidget);
    });

    testWidgets('a plain built-in reads in its own units', (tester) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      await tapKey(tester, 'fx_card_t1');

      // t1 is a filter at its defaults: cutoff 0.5 is 20 x 900^0.5 = 600 Hz,
      // resonance 0.2 is 20%.
      final cutoff = find.byKey(const Key('fx_param_0'));
      final resonance = find.byKey(const Key('fx_param_1'));
      expect(
        find.descendant(of: cutoff, matching: find.text('600 Hz')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: resonance, matching: find.text('20%')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: cutoff,
          matching: find.text(l10nOf(tester).paramCutoff),
        ),
        findsOneWidget,
      );
      expect(find.text('0.50'), findsNothing);
    });

    group('the Pre/Post switch', () {
      testWidgets('is offered on a recorded track, with the consequence line '
          'that goes with it', (tester) async {
        await pump(tester, destination: const FxDestination.recordedTrack(0));
        await tapKey(tester, 'fx_card_t1');

        expect(find.byKey(const Key('fx_placement_pre')), findsOneWidget);
        // t1 is Pre, so the line says what Pre means.
        expect(find.text(l10nOf(tester).fxPlacementPreHint), findsOneWidget);
      });

      testWidgets('moves the instance to the END of the other stage, through '
          "that stage's own owner", (tester) async {
        await pump(tester, destination: const FxDestination.recordedTrack(0));
        await tapKey(tester, 'fx_card_t1');
        await tapKey(tester, 'fx_placement_post');

        // A whole-chain write, because the switch moves an INSTANCE and an
        // instance can be a rack of six pedals. And to the end of the Post
        // run, not to where it stood: reorder is the separate, cancellable
        // surface that arranges a stage.
        final written = lastTrackWrite();
        expect(written.last.slotId, 't1');
        expect(written.last.placement, FxPlacement.post);
        expect(fxPreCount(written), 1);
      });

      testWidgets('is NOT offered on an output, whose stage is fixed after '
          'its own mix', (tester) async {
        await pump(tester, destination: const FxDestination.output(0));
        await tapKey(tester, 'fx_card_o1');

        expect(find.byType(FxEffectEditor), findsOneWidget);
        expect(find.byKey(const Key('fx_placement_pre')), findsNothing);
        expect(find.byKey(const Key('fx_placement_hint')), findsNothing);
      });

      testWidgets('is NOT offered on All tracks either', (tester) async {
        await pump(tester, destination: const FxDestination.allTracks());
        await tapKey(tester, 'fx_card_a1');

        expect(find.byType(FxEffectEditor), findsOneWidget);
        expect(find.byKey(const Key('fx_placement_pre')), findsNothing);
      });
    });

    group('channel handling', () {
      testWidgets('the output choice renames the placement control, because '
          'the same control is doing a different job', (tester) async {
        await pump(tester, destination: const FxDestination.recordedTrack(0));
        await tapKey(tester, 'fx_card_t1');

        // Stereo out places the two sides against each other.
        expect(find.text(l10nOf(tester).fxBalance), findsOneWidget);
        expect(find.text(l10nOf(tester).fxPan), findsNothing);
      });

      testWidgets('writes input, output and placement as ONE change', (
        tester,
      ) async {
        await pump(tester, destination: const FxDestination.recordedTrack(0));
        await tapKey(tester, 'fx_card_t1');
        await tapKey(tester, 'fx_output_mono');

        final written = lastTrackWrite();

        // The one field the control touched changed, and the other three
        // came through untouched: the four are one control, and writing the
        // output alone would silently reset the rest.
        expect(written.first.channels.output, FxChannelOutput.mono);
        expect(written.first.channels.input, FxChannelInput.monoSum);
        expect(written.first.channels.placement, -0.5);
        expect(written.first.channels.level, 0.8);
        expect(written.first.slotId, 't1');
      });

      testWidgets('the input menu writes the chosen input', (tester) async {
        await pump(tester, destination: const FxDestination.recordedTrack(0));
        await tapKey(tester, 'fx_card_t1');
        await tapKey(tester, 'fx_input_choice');
        await tapKey(tester, 'fx_input_left');

        final written = lastTrackWrite();
        expect(written.first.channels.input, FxChannelInput.left);
        expect(written.first.channels.placement, -0.5);
      });

      testWidgets('the balance reads Centre at rest rather than a number', (
        tester,
      ) async {
        await pump(tester, destination: const FxDestination.recordedTrack(0));
        // t3 is at its defaults; t1 is deliberately not.
        await tapKey(tester, 'fx_card_t3');

        expect(find.text(l10nOf(tester).fxCentre), findsOneWidget);
      });
    });

    group('the rack', () {
      Future<void> pumpRack(WidgetTester tester) => pump(
        tester,
        destination: const FxDestination.recordedTrack(0),
        state: _rackRig,
      );

      /// The chain the last structural write pushed.
      List<TrackEffect> lastChain() => lastTrackWrite();

      testWidgets("the track's Solo sits in the editor's titlebar and toggles "
          'the same Solo as the Mixer', (tester) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_card_R1');

        final solo = find.byKey(const Key('fx_track_solo'));
        expect(solo, findsOneWidget);
        // The pen's place: the left end of the titlebar's row, which now
        // ends at the page's 32 inset rather than 36 (#1590).
        expect(tester.getTopLeft(solo), const Offset(926 + 4, 52 + 96));
        expect(tester.getSize(solo), const Size(49, 24));
        await tester.tap(solo);
        await tester.pump();
        verify(() => bloc.add(const LooperTrackSoloToggled(0))).called(1);
      });

      testWidgets('a soloed track reads its Solo as on', (tester) async {
        final track = _rackRig.tracks.first;
        await pump(
          tester,
          destination: const FxDestination.recordedTrack(0),
          state: LooperState(
            tracks: [
              Track(
                state: TrackState.playing,
                solo: true,
                lanes: track.lanes,
                effects: track.effects,
              ),
            ],
          ),
        );
        await tapKey(tester, 'fx_card_R1');

        expect(
          tester.getSemantics(find.byKey(const Key('fx_track_solo'))),
          isSemantics(
            isSelected: true,
            label: l10nOf(tester).a11yMixerUnsolo(1),
          ),
        );
      });

      testWidgets('is ONE card on the chain, named by the rack and saying how '
          'many pedals it holds', (tester) async {
        await pumpRack(tester);

        // Three modules, one card — and the standalones on either side are
        // still their own.
        expect(find.byKey(const Key('fx_card_R1')), findsOneWidget);
        expect(find.byKey(const Key('fx_card_r1a')), findsNothing);
        expect(find.text('Funk Wah'), findsOneWidget);
        expect(find.text(l10nOf(tester).fxModuleCount(3)), findsOneWidget);
      });

      testWidgets("the card's power switches the rack as one thing and keeps "
          "each pedal's own switch (#1711)", (tester) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_power_R1');

        verify(
          () => repository.setRackEnabled(
            address: const FxAddress(stage: FxStage.track),
            rackId: 'R1',
            enabled: false,
          ),
        ).called(1);
        verifyNever(
          () => repository.setTrackEffectEnabled(
            channel: any(named: 'channel'),
            index: any(named: 'index'),
            enabled: any(named: 'enabled'),
          ),
        );
        // The card reads the rack's switch, so the same switch turns it back
        // on.
        await tapKey(tester, 'fx_power_R1');
        verify(
          () => repository.setRackEnabled(
            address: const FxAddress(stage: FxStage.track),
            rackId: 'R1',
            enabled: true,
          ),
        ).called(1);
      });

      testWidgets('opens into one column per pedal, each with its own power '
          'and controls', (tester) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_card_R1');

        expect(find.byType(FxRackEditor), findsOneWidget);
        expect(find.byKey(const Key('fx_pedal_r1a')), findsOneWidget);
        expect(find.byKey(const Key('fx_pedal_r1b')), findsOneWidget);
        expect(find.byKey(const Key('fx_pedal_r1c')), findsOneWidget);
        // Two cables for three pedals.
        expect(find.byKey(const Key('fx_pedal_cable_1')), findsOneWidget);
        expect(find.byKey(const Key('fx_pedal_cable_2')), findsOneWidget);
      });

      testWidgets("a factory module on a built-in reads in the built-in's "
          'units, which are what it plays', (tester) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_card_R1');

        // r1a is the rack's Delay module at its defaults (0.35 each), on the
        // built-in delay, which plays 0.35 as 350 ms.
        final pedal = find.byKey(const Key('fx_pedal_r1a'));
        expect(
          find.descendant(of: pedal, matching: find.text('350 ms')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: pedal, matching: find.text('0.35')),
          findsNothing,
        );
      });

      testWidgets("a pedal this build cannot process keeps the catalogue's "
          'name and says so, rather than offering controls that reach '
          'nothing', (tester) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_card_R1');

        expect(find.text('Pumper'), findsOneWidget);
        expect(find.text(l10nOf(tester).fxModuleUnavailable), findsOneWidget);
      });

      testWidgets("a pedal's own power is its own, not the rack's", (
        tester,
      ) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_card_R1');
        await tapKey(tester, 'fx_pedal_power_r1a');

        verify(
          () => repository.setTrackEffectEnabled(
            channel: 0,
            index: 1,
            enabled: false,
          ),
        ).called(1);
      });

      testWidgets('the rack level reads in dB, unity at 0.0 dB, and reaches '
          '+12 dB', (tester) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_card_R1');

        final l10n = l10nOf(tester);
        expect(
          find.descendant(
            of: find.byKey(const Key('fx_rack_level')),
            matching: find.text(l10n.fxValueDb(0)),
          ),
          findsOneWidget,
        );
        expect(l10n.fxValueDb(-1.3), '-1.3 dB');

        await tester.drag(
          find.byKey(const Key('fx_rack_level')),
          const Offset(400, 0),
        );
        await tester.pumpAndSettle();

        final level = lastTrackWrite()[3].channels.level;
        expect(fxRackLevelDb(level), 12);
        expect(level, greaterThan(2));

        await doubleTap(tester, find.byKey(const Key('fx_rack_level')));
        expect(lastTrackWrite()[3].channels.level, FxChannels.defaults.level);
      });

      testWidgets('the footer writes the input to the first pedal and the '
          'level to the last', (tester) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_card_R1');
        await tester.drag(
          find.byKey(const Key('fx_rack_level')),
          const Offset(-60, 0),
        );
        await tester.pumpAndSettle();

        final written = lastTrackWrite();

        // The last pedal, because that is where the engine applies a level —
        // after the rack's effects, which is what the control says it does.
        expect(written[3].slotId, 'r1c');
        expect(written[3].channels.level, lessThan(1));
      });

      testWidgets('rename writes every pedal and leaves the rack id alone', (
        tester,
      ) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_card_R1');
        await tapKey(tester, 'fx_rack_options');
        await tapKey(tester, 'fx_option_rename');
        // The console's one keyboard takes physical keys too, which is how a
        // test types into it.
        await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        final chain = lastChain();
        final rack = chain.where((fx) => fx.rack?.id == 'R1').toList();
        expect(rack, hasLength(3));
        expect(rack.every((fx) => fx.rack!.name == 'Funk Wahv'), isTrue);
        // The rack's identity survives its name changing, and the standalone
        // effects on either side are untouched.
        expect(chain.map((fx) => fx.slotId), ['p1', 'r1a', 'r1b', 'r1c', 's1']);
      });

      testWidgets('Remove rack asks first, saying what it leaves alone, then '
          'takes every pedal and leaves its neighbours', (tester) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_card_R1');
        await tapKey(tester, 'fx_rack_options');
        await tapKey(tester, 'fx_option_remove');

        // The accepted rule, said where it matters: removing a rack from a
        // chain leaves the sounds saved from it in My presets.
        expect(find.text(l10nOf(tester).fxRemoveRackBody), findsOneWidget);
        await tester.tap(find.text(l10nOf(tester).fxRemoveRack));
        await tester.pumpAndSettle();

        expect(lastChain().map((fx) => fx.slotId), ['p1', 's1']);
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
      });

      testWidgets(
        'a refused rack removal keeps the editor and reports failure',
        (tester) async {
          await pumpRack(tester);
          when(
            () => repository.setTrackEffects(
              channel: 0,
              effects: any(named: 'effects'),
            ),
          ).thenReturn(EngineResult.invalid);
          await tapKey(tester, 'fx_card_R1');
          await tapKey(tester, 'fx_rack_options');
          await tapKey(tester, 'fx_option_remove');
          await tester.tap(find.text(l10nOf(tester).fxRemoveRack));
          await tester.pumpAndSettle();

          expect(find.byType(FxRackEditor), findsOneWidget);
          expect(said.titles, [l10nOf(tester).fxChangeNotApplied]);
          await tester.pump(const Duration(seconds: 4));
          await tester.pumpAndSettle();
        },
      );

      testWidgets('Remove an effect takes one pedal and keeps the rack', (
        tester,
      ) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_card_R1');
        await tapKey(tester, 'fx_rack_options');
        await tapKey(tester, 'fx_option_remove-one');
        await tapKey(tester, 'fx_option_r1b');

        final chain = lastChain();
        expect(chain.map((fx) => fx.slotId), ['p1', 'r1a', 'r1c', 's1']);
        expect(fxChainGroups(chain).map(fxGroupId), ['p1', 'R1', 's1']);
      });

      testWidgets('Reorder effects arranges the pedals inside the rack and '
          'nothing else', (tester) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_card_R1');
        await tapKey(tester, 'fx_rack_options');
        await tapKey(tester, 'fx_option_reorder');
        // The first pedal is picked by default; move it right once.
        await tapKey(tester, 'fx_move_right');
        await tapKey(tester, 'fx_reorder_done');

        expect(lastChain().map((fx) => fx.slotId), [
          'p1',
          'r1b',
          'r1a',
          'r1c',
          's1',
        ]);
      });

      testWidgets('Reorder is cancellable: Cancel after several moves writes '
          'nothing at all', (tester) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_card_R1');
        await tapKey(tester, 'fx_rack_options');
        await tapKey(tester, 'fx_option_reorder');
        await tapKey(tester, 'fx_move_right');
        await tapKey(tester, 'fx_move_right');
        await tapKey(tester, 'fx_reorder_cancel');

        verifyNever(
          () => repository.setTrackEffects(
            channel: 0,
            effects: any(named: 'effects'),
          ),
        );
      });
    });

    group('saved sounds', () {
      Future<void> pumpRack(WidgetTester tester) => pump(
        tester,
        destination: const FxDestination.recordedTrack(0),
        state: _rackRig,
      );

      /// Lets a confirmation toast close, rather than leave its timer
      /// pending past the end of the test.
      Future<void> settleToast(WidgetTester tester) async {
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
      }

      /// Types [text] into the console's one keyboard and commits it.
      Future<void> typeName(WidgetTester tester, String text) async {
        for (final unit in text.codeUnits) {
          await tester.sendKeyEvent(
            LogicalKeyboardKey(unit),
            character: String.fromCharCode(unit),
          );
        }
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        await settleToast(tester);
      }

      /// Empties the name field, so a test can type its own from scratch.
      Future<void> clearName(WidgetTester tester, int length) async {
        for (var i = 0; i < length; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
        }
        await tester.pumpAndSettle();
      }

      testWidgets('Save preset copies the rack under the name the player '
          'gives it, and does NOT rename the rack itself', (tester) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_card_R1');
        await tapKey(tester, 'fx_rack_save');
        await clearName(tester, 'Funk Wah'.length);
        await typeName(tester, 'verse');

        final saved = presets.state.single;
        expect(saved.name, 'verse');
        expect(saved.entries, hasLength(3));
        // The instance on the chain is untouched: no write went out at all.
        verifyNever(
          () => repository.setTrackEffects(
            channel: 0,
            effects: any(named: 'effects'),
          ),
        );
        expect(find.text('Funk Wah'), findsWidgets);
      });

      testWidgets('a name already taken asks, and Replace rewrites that '
          'definition rather than adding a second row', (tester) async {
        await pumpRack(tester);
        await presets.save(
          name: 'verse',
          entries: [_fx('old', TrackEffectType.echo)],
        );
        await tester.pumpAndSettle();
        await tapKey(tester, 'fx_card_R1');
        await tapKey(tester, 'fx_rack_save');
        await clearName(tester, 'Funk Wah'.length);
        await typeName(tester, 'verse');

        expect(find.text(l10nOf(tester).fxPresetExists), findsOneWidget);
        await tapKey(tester, 'fx_option_replace');
        await settleToast(tester);

        expect(presets.state, hasLength(1));
        expect(presets.state.single.entries, hasLength(3));
      });

      testWidgets('cancelling the question keeps the previous preset', (
        tester,
      ) async {
        await pumpRack(tester);
        await presets.save(
          name: 'verse',
          entries: [_fx('old', TrackEffectType.echo)],
        );
        await tester.pumpAndSettle();
        await tapKey(tester, 'fx_card_R1');
        await tapKey(tester, 'fx_rack_save');
        await clearName(tester, 'Funk Wah'.length);
        await typeName(tester, 'verse');
        await tapKey(tester, 'fx_options_cancel');

        expect(presets.state.single.entries, hasLength(1));
      });

      testWidgets('My presets lists the saved sounds, and recalling one adds '
          'a NEW instance rather than a reference', (tester) async {
        await pumpRack(tester);
        await presets.save(
          name: 'verse',
          entries: [
            _fx('old1', TrackEffectType.echo),
            _fx('old2', TrackEffectType.reverb, enabled: false),
          ],
          art: 'guitar',
        );
        await tester.pumpAndSettle();
        await tapKey(tester, 'fx_add_effects');
        await tapKey(tester, 'fx_library_saved');

        expect(find.text('verse'), findsOneWidget);
        await tapKey(tester, 'fx_saved_${presets.state.single.id}');

        final appended = (
          entries: lastTrackWrite()
              .skip(_rackRig.tracks.first.effects.length)
              .toList(),
        );

        // Its own rack, so it is its own thing on the chain; each pedal on
        // or off as it was saved; and the destination's placement, because
        // placement belongs to where a sound is used, not to the sound.
        final racks = appended.entries.map((e) => e.rack).toSet();
        expect(racks, hasLength(1));
        expect(racks.single!.name, 'verse');
        expect(racks.single!.id, isNot('R1'));
        expect(appended.entries.map((e) => e.enabled), [true, false]);
        expect(
          appended.entries.every((e) => e.placement == FxPlacement.post),
          isTrue,
        );
      });

      testWidgets('a saved single effect recalls as a single effect, not a '
          'rack of one', (tester) async {
        await pumpRack(tester);
        await presets.save(
          name: 'just echo',
          entries: [_fx('old', TrackEffectType.echo)],
        );
        await tester.pumpAndSettle();
        await tapKey(tester, 'fx_add_effects');
        await tapKey(tester, 'fx_library_saved');
        await tapKey(tester, 'fx_saved_${presets.state.single.id}');

        final appended = (
          entries: lastTrackWrite()
              .skip(_rackRig.tracks.first.effects.length)
              .toList(),
        );

        expect(appended.entries.single.rack, isNull);
      });

      testWidgets('My presets says so when nothing has been saved', (
        tester,
      ) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_add_effects');
        await tapKey(tester, 'fx_library_saved');

        expect(find.byKey(const Key('fx_saved_empty')), findsOneWidget);
      });

      testWidgets('Delete asks first and says what it does not affect', (
        tester,
      ) async {
        await pumpRack(tester);
        await presets.save(
          name: 'verse',
          entries: [_fx('old', TrackEffectType.echo)],
        );
        await tester.pumpAndSettle();
        await tapKey(tester, 'fx_add_effects');
        await tapKey(tester, 'fx_library_saved');
        await tapKey(tester, 'fx_saved_delete_${presets.state.single.id}');

        expect(find.text(l10nOf(tester).fxPresetDeleteBody), findsOneWidget);
        await tester.tap(find.text(l10nOf(tester).fxPresetDelete).last);
        await tester.pumpAndSettle();

        expect(presets.state, isEmpty);
      });

      testWidgets('moving a preset off this console is drawn and inert, '
          'because that domain is not built', (tester) async {
        await pumpRack(tester);
        await presets.save(
          name: 'verse',
          entries: [_fx('old', TrackEffectType.echo)],
        );
        await tester.pumpAndSettle();
        await tapKey(tester, 'fx_add_effects');
        await tapKey(tester, 'fx_library_saved');

        for (final key in [
          'fx_presets_import',
          'fx_presets_export_all',
          'fx_saved_export_${presets.state.single.id}',
        ]) {
          expect(
            tester.widget<LoopOutlinedButton>(find.byKey(Key(key))).onTap,
            isNull,
            reason: key,
          );
        }
      });
    });

    group('reordering the destination chain', () {
      Future<void> pumpRack(WidgetTester tester) => pump(
        tester,
        destination: const FxDestination.recordedTrack(0),
        state: _rackRig,
      );

      testWidgets('arranges whole racks, not their pedals', (tester) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_reorder');

        // Three cards for five entries: the Pre standalone, the rack, and the
        // Post standalone.
        expect(find.byKey(const Key('fx_reorder_p1')), findsOneWidget);
        expect(find.byKey(const Key('fx_reorder_R1')), findsOneWidget);
        expect(find.byKey(const Key('fx_reorder_s1')), findsOneWidget);
        expect(find.byKey(const Key('fx_reorder_r1a')), findsNothing);
      });

      testWidgets('will not carry a card across the Pre/Post break', (
        tester,
      ) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_reorder');

        // p1 is the only Pre card, so it has nowhere to go: moving it right
        // would put it in the Post run, which only the explicit switch does.
        final right = tester.widget<LoopOutlinedButton>(
          find.byKey(const Key('fx_move_right')),
        );
        expect(right.onTap, isNull);
        // And no cable is drawn across the break.
        expect(find.byKey(const Key('fx_reorder_cable_1')), findsNothing);
      });

      testWidgets('commits the new order on Done', (tester) async {
        await pumpRack(tester);
        await tapKey(tester, 'fx_reorder');
        await tester.tap(find.byKey(const Key('fx_reorder_R1')));
        await tester.pumpAndSettle();
        await tapKey(tester, 'fx_move_right');
        await tapKey(tester, 'fx_reorder_done');

        expect(lastTrackWrite().map((fx) => fx.slotId), [
          'p1',
          's1',
          'r1a',
          'r1b',
          'r1c',
        ]);
      });

      testWidgets('a pedal edit while Reorder is open survives Done', (
        tester,
      ) async {
        final updates = StreamController<LooperState>.broadcast();
        addTearDown(updates.close);
        await pump(
          tester,
          destination: const FxDestination.recordedTrack(0),
          state: _rackRig,
          updates: updates.stream,
        );
        await tapKey(tester, 'fx_reorder');

        final changed = [
          for (final effect in _rackRig.tracks.single.effects)
            if (effect.slotId == 'r1a')
              (effect as BuiltInEffect).copyWith(
                params: const [0.41, 0.32, 0.23, 0.14],
              )
            else
              effect,
        ];
        when(() => repository.allTrackChains())
            .thenReturn({0: FxChainEnvelope(entries: changed)});
        when(() => repository.trackEffects(0)).thenReturn(changed);
        updates.add(
          LooperState(
            tracks: [
              Track(
                state: TrackState.playing,
                lanes: _rackRig.tracks.single.lanes,
                effects: changed,
              ),
            ],
            status: _rackRig.status,
            outputBusCount: 2,
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('fx_reorder_R1')));
        await tester.pumpAndSettle();
        await tapKey(tester, 'fx_move_right');
        await tapKey(tester, 'fx_reorder_done');

        final written = lastTrackWrite();
        expect(
          (written.firstWhere((e) => e.slotId == 'r1a') as BuiltInEffect).params
              .take(3),
          const [0.41, 0.32, 0.23],
        );
      });

      testWidgets('a disabled destination stays visibly bypassed', (
        tester,
      ) async {
        final disabled = LooperState(
          tracks: [
            Track(
              state: TrackState.playing,
              lanes: _rackRig.tracks.single.lanes,
              effects: _rackRig.tracks.single.effects,
              chainEnabled: false,
            ),
          ],
          status: _rackRig.status,
          outputBusCount: 2,
        );
        await pump(
          tester,
          destination: const FxDestination.recordedTrack(0),
          state: disabled,
        );

        expect(
          tester.widget<FxChainStrip>(find.byType(FxChainStrip)).chainEnabled,
          isFalse,
        );
      });
    });

    testWidgets("a live input's edits go through the monitor cubit", (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.liveInput(0));
      await tapKey(tester, 'fx_card_m1');
      await tapKey(tester, 'fx_placement_post');

      final pushed =
          verify(
                () => repository.setMonitorEffects(
                  input: 0,
                  effects: captureAny(named: 'effects'),
                ),
              ).captured.last
              as List<TrackEffect>;

      // Through the cubit that owns the Input stage, and re-placed at the end
      // of its destination stage rather than edited where it stood.
      final moved = pushed.firstWhere((e) => e.slotId == 'm1');
      expect(moved.placement, FxPlacement.post);
      expect(pushed.last.slotId, 'm1');
      verifyNever(
        () => repository.setTrackEffects(
          channel: any(named: 'channel'),
          effects: any(named: 'effects'),
        ),
      );
    });
  });

  group('adding a factory rack again', () {
    // Track 0 already holds the rack built from Acoustic Rhythm 1.
    final withRack = LooperState(
      tracks: [
        Track(
          state: _rig.tracks.first.state,
          lanes: _rig.tracks.first.lanes,
          effects: [
            ..._rig.tracks.first.effects,
            for (final (i, module) in ['Compressor', 'Reverb', 'Delay'].indexed)
              BuiltInEffect(
                type: TrackEffectType.none,
                slotId: 'old-$i',
                enabled: false,
                rack: const FxRack(
                  id: 'old-rack',
                  name: 'Acoustic Rhythm 1',
                  art: 'edsguitar',
                ),
                module: module,
                presetId: 'ed53e7b8',
              ),
          ],
        ),
        _rig.tracks[1],
      ],
      status: _rig.status,
      outputBusCount: 2,
    );
    final bound = ControlState(
      globalBindings: PedalBindingSet([
        PedalBinding(
          key: const PedalBindingKey(button: PedalButton.track1, bank: 0),
          target: const FxSlotTarget(
            address: FxAddress(stage: FxStage.track),
            slotId: 'old-1',
          ).canonicalString(),
        ),
      ]),
    );

    Future<void> chooseTheSameRack(WidgetTester tester) async {
      await tapKey(tester, 'fx_add_effects');
      await tapKey(tester, 'fx_library_family_edsguitar');
      await tapKey(tester, 'fx_preset_ed53e7b8');
    }

    testWidgets('a switch bound to the rack itself is asked about in the same '
        'question, and removed with the pedals (#1711)', (tester) async {
      await pump(
        tester,
        destination: const FxDestination.recordedTrack(0),
        state: withRack,
        controlState: ControlState(
          globalBindings: PedalBindingSet([
            ...bound.globalBindings.bindings,
            PedalBinding(
              key: const PedalBindingKey(button: PedalButton.track2, bank: 0),
              target: const FxRackTarget(
                address: FxAddress(stage: FxStage.track),
                rackId: 'old-rack',
              ).canonicalString(),
            ),
          ]),
        ),
      );
      await chooseTheSameRack(tester);

      final l10n = l10nOf(tester);
      // One question, counting the rack's binding with its pedal's.
      expect(find.text(l10n.fxReAddRackBody(2)), findsOneWidget);
      await tapKey(tester, 'console_confirm_confirm');

      final racks = verify(
        () => control.removeFxAssignments(
          const FxAddress(stage: FxStage.track),
          {'old-0', 'old-1', 'old-2'},
          rackIds: captureAny(named: 'rackIds'),
        ),
      ).captured;
      expect(racks, [
        {'old-rack'},
      ]);
    });

    testWidgets('asks first when assignments point at it, and says how many', (
      tester,
    ) async {
      await pump(
        tester,
        destination: const FxDestination.recordedTrack(0),
        state: withRack,
        controlState: bound,
      );
      await chooseTheSameRack(tester);

      final l10n = l10nOf(tester);
      expect(find.text(l10n.fxReAddRackTitle('Acoustic Rhythm 1')), findsOne);
      expect(find.text(l10n.fxReAddRackBody(1)), findsOneWidget);
      await tapKey(tester, 'console_confirm_cancel');

      // Kept: nothing was written, and no assignment was touched.
      verifyNever(
        () => repository.setTrackEffects(
          channel: 0,
          effects: any(named: 'effects'),
        ),
      );
      verifyNever(
        () => control.removeFxAssignments(
          any(),
          any(),
          rackIds: any(named: 'rackIds'),
        ),
      );
    });

    testWidgets('confirmed, it replaces the rack in place with new pedals', (
      tester,
    ) async {
      await pump(
        tester,
        destination: const FxDestination.recordedTrack(0),
        state: withRack,
        controlState: bound,
      );
      await chooseTheSameRack(tester);
      await tapKey(tester, 'console_confirm_confirm');

      final written = lastTrackWrite();
      expect(written, hasLength(withRack.tracks.first.effects.length));
      final rack = fxChainGroups(written).last;
      expect(rack.rack!.id, isNot('old-rack'));
      expect(rack.entries.map((fx) => fx.slotId), isNot(contains('old-1')));
      expect(
        rack.entries.every(
          (fx) => fx is BuiltInEffect && fx.presetId == 'ed53e7b8',
        ),
        isTrue,
      );
      // The new pedals take the preset's states, not the old rack's (all
      // off): the compressor and reverb on, the delay off.
      expect(
        {for (final fx in rack.entries) fx.module: fx.enabled},
        {'Compressor': true, 'Reverb': true, 'Delay': false},
      );
      // The old pedals' assignments are removed, as the dialog said.
      verify(
        () => control.removeFxAssignments(
          const FxAddress(stage: FxStage.track),
          {'old-0', 'old-1', 'old-2'},
          rackIds: captureAny(named: 'rackIds'),
        ),
      ).called(1);
    });

    testWidgets('an assignment store that cannot save shows the storage '
        'notice', (tester) async {
      await pump(
        tester,
        destination: const FxDestination.recordedTrack(0),
        state: withRack,
        controlState: bound,
      );
      when(
        () => control.removeFxAssignments(
          any(),
          any(),
          rackIds: any(named: 'rackIds'),
        ),
      ).thenAnswer((_) async => false);
      await chooseTheSameRack(tester);
      await tapKey(tester, 'console_confirm_confirm');

      expect(said.titles, [l10nOf(tester).storageActionFailed]);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('with no assignments to it, it is replaced without asking', (
      tester,
    ) async {
      await pump(
        tester,
        destination: const FxDestination.recordedTrack(0),
        state: withRack,
      );
      await chooseTheSameRack(tester);

      expect(find.byKey(const Key('console_confirm_confirm')), findsNothing);
      final written = lastTrackWrite();
      expect(written, hasLength(withRack.tracks.first.effects.length));
      expect(fxChainGroups(written).last.rack!.id, isNot('old-rack'));
      verifyNever(
        () => control.removeFxAssignments(
          any(),
          any(),
          rackIds: any(named: 'rackIds'),
        ),
      );
    });
  });

  group('effects power (#1452)', () {
    /// [state] with track 0's Track-stage chain, output 0's chain and the All
    /// tracks chain switched off as [off] says.
    LooperState chainsOff(
      LooperState state, {
      bool track = false,
      bool output = false,
      bool allTracks = false,
    }) => LooperState(
      tracks: [
        for (final (i, t) in state.tracks.indexed)
          Track(
            channel: t.channel,
            state: t.state,
            lanes: t.lanes,
            effects: t.effects,
            chainEnabled: !(track && i == 0),
          ),
      ],
      outputChains: {
        for (final entry in state.outputChains.entries)
          entry.key: FxChainEnvelope(
            entries: entry.value.entries,
            chainEnabled: !(output && entry.key == 0),
          ),
      },
      allTracksChain: FxChainEnvelope(
        entries: state.allTracksChain.entries,
        chainEnabled: !allTracks,
      ),
      status: state.status,
      outputBusCount: state.outputBusCount,
    );

    /// Input 0's chain, switched as the repository last heard, with every
    /// write published to the monitor cubit as the repository does.
    void stageInputs(Map<int, bool> chainOn) {
      when(
        () => repository.monitorChainEnabled(any()),
      ).thenAnswer((call) => chainOn[call.positionalArguments.single] ?? true);
      when(() => repository.allMonitors()).thenAnswer(
        (_) => {
          0: InputMonitor(
            input: 0,
            effects: monitorEntries,
            chainEnabled: chainOn[0] ?? true,
          ),
          for (final input in chainOn.keys.where((i) => i != 0))
            input: InputMonitor(input: input, chainEnabled: chainOn[input]!),
        },
      );
      when(
        () => repository.setMonitorChainEnabled(
          input: any(named: 'input'),
          enabled: any(named: 'enabled'),
        ),
      ).thenAnswer((call) {
        final input = call.namedArguments[#input]! as int;
        chainOn[input] = call.namedArguments[#enabled]! as bool;
        monitorChanges.add(input);
        return EngineResult.ok;
      });
    }

    bool selected(WidgetTester tester, String key) =>
        tester.widget<LoopChoiceButton>(find.byKey(Key(key))).selected;

    testWidgets('an input whose effects are off says so over its racks, and '
        'Turn effects on brings them back', (tester) async {
      stageInputs({0: false});
      await pump(tester, destination: const FxDestination.liveInput(0));
      final l10n = l10nOf(tester);

      expect(selected(tester, 'fx_chain_power_off'), isTrue);
      expect(selected(tester, 'fx_chain_power_on'), isFalse);
      expect(find.byKey(const Key('fx_chain_off_notice')), findsOneWidget);
      expect(find.text(l10n.fxChainOffInputConsequence), findsOneWidget);
      // The racks under the band stay dimmed.
      expect(
        tester.widget<FxChainStrip>(find.byType(FxChainStrip)).chainEnabled,
        isFalse,
      );

      await tapKey(tester, 'fx_chain_turn_on');

      verify(() => repository.setMonitorChainEnabled(input: 0, enabled: true))
          .called(1);
      expect(find.byKey(const Key('fx_chain_off_notice')), findsNothing);
      expect(selected(tester, 'fx_chain_power_on'), isTrue);
    });

    testWidgets("Off and On switch the input's effects from the page", (
      tester,
    ) async {
      stageInputs({0: true});
      await pump(tester, destination: const FxDestination.liveInput(0));

      expect(find.byKey(const Key('fx_chain_off_notice')), findsNothing);
      await tapKey(tester, 'fx_chain_power_off');
      verify(() => repository.setMonitorChainEnabled(input: 0, enabled: false))
          .called(1);
      expect(find.byKey(const Key('fx_chain_off_notice')), findsOneWidget);

      await tapKey(tester, 'fx_chain_power_on');
      verify(() => repository.setMonitorChainEnabled(input: 0, enabled: true))
          .called(1);
      expect(find.byKey(const Key('fx_chain_off_notice')), findsNothing);
    });

    testWidgets('a source card says Effects off before it is selected', (
      tester,
    ) async {
      stageInputs({0: true, 1: false});
      await pump(tester, destination: const FxDestination.liveInput(0));
      final l10n = l10nOf(tester);

      Finder status(String card) => find.descendant(
        of: find.byKey(Key(card)),
        matching: find.text(l10n.fxChainOffCard),
      );
      expect(status('fx_input_card_1'), findsOneWidget);
      expect(status('fx_input_card_0'), findsNothing);
      // Input 0 is on: no band.
      expect(find.byKey(const Key('fx_chain_off_notice')), findsNothing);
    });

    for (final (label, destination, off, card)
        in <(String, FxDestination, LooperState Function(LooperState), String)>[
          (
            'a track',
            const FxDestination.recordedTrack(0),
            (s) => chainsOff(s, track: true),
            'fx_track_card_0',
          ),
          (
            'All tracks',
            const FxDestination.allTracks(),
            (s) => chainsOff(s, allTracks: true),
            'fx_all_tracks',
          ),
          (
            'an output',
            const FxDestination.output(0),
            (s) => chainsOff(s, output: true),
            'fx_output_card_0',
          ),
        ]) {
      testWidgets('$label whose effects are off names its own consequence '
          'and turns them on through its own writer', (tester) async {
        when(
          () => repository.setTrackChainEnabled(
            channel: any(named: 'channel'),
            enabled: any(named: 'enabled'),
          ),
        ).thenReturn(EngineResult.ok);
        when(
          () => repository.setAllTracksChainEnabled(
            enabled: any(named: 'enabled'),
          ),
        ).thenReturn(EngineResult.ok);
        when(
          () => repository.setOutputChainEnabled(
            bus: any(named: 'bus'),
            enabled: any(named: 'enabled'),
          ),
        ).thenReturn(EngineResult.ok);
        final updates = StreamController<LooperState>.broadcast();
        addTearDown(updates.close);
        await pump(
          tester,
          destination: destination,
          state: off(_rig),
          updates: updates.stream,
        );
        // After the pump, which stages every chain on.
        when(() => repository.trackChainEnabled(0)).thenReturn(false);
        when(() => repository.allTracksChainEnabled).thenReturn(false);
        when(() => repository.outputChainEnabled(0)).thenReturn(false);
        final l10n = l10nOf(tester);
        final stage = destination.address!.stage;
        final consequence = fxChainOffConsequence(l10n, stage);

        expect(find.text(consequence), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(Key(card)),
            matching: find.text(l10n.fxChainOffCard),
          ),
          findsOneWidget,
        );

        await tapKey(tester, 'fx_chain_turn_on');

        verify(switch (stage) {
          FxStage.track => () => repository.setTrackChainEnabled(
            channel: 0,
            enabled: true,
          ),
          FxStage.allTracks => () => repository.setAllTracksChainEnabled(
            enabled: true,
          ),
          _ => () => repository.setOutputChainEnabled(bus: 0, enabled: true),
        }).called(1);
        // The rig publishes the change; the band goes with it.
        updates.add(_rig);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('fx_chain_off_notice')), findsNothing);
      });
    }

    testWidgets('with the effects on, nothing says they are off', (
      tester,
    ) async {
      await pump(tester, destination: const FxDestination.recordedTrack(0));
      final l10n = l10nOf(tester);

      expect(find.byKey(const Key('fx_chain_off_notice')), findsNothing);
      expect(find.text(l10n.fxChainOffCard), findsNothing);
      expect(selected(tester, 'fx_chain_power_on'), isTrue);
    });

    group('in the editors', () {
      Future<StreamController<LooperState>> openOff(
        WidgetTester tester,
        LooperState rig,
        String card,
      ) async {
        when(
          () => repository.setTrackChainEnabled(
            channel: any(named: 'channel'),
            enabled: any(named: 'enabled'),
          ),
        ).thenReturn(EngineResult.ok);
        final updates = StreamController<LooperState>.broadcast();
        addTearDown(updates.close);
        await pump(
          tester,
          destination: const FxDestination.recordedTrack(0),
          state: chainsOff(rig, track: true),
          updates: updates.stream,
        );
        when(() => repository.trackChainEnabled(0)).thenReturn(false);
        await tapKey(tester, card);
        return updates;
      }

      testWidgets('the rack editor shows the power and the band, dims the '
          'pedals, and keeps their switches working', (tester) async {
        final updates = await openOff(tester, _rackRig, 'fx_card_R1');
        final l10n = l10nOf(tester);

        expect(find.byType(FxRackEditor), findsOneWidget);
        expect(selected(tester, 'fx_chain_power_off'), isTrue);
        expect(find.text(l10n.fxChainOffHere), findsOneWidget);
        expect(
          tester
              .widget<Opacity>(find.byKey(const Key('fx_pedal_strip')))
              .opacity,
          lessThan(1),
        );

        // A pedal's own switch still writes, so a sound can be prepared.
        when(
          () => repository.setTrackEffectEnabled(
            channel: 0,
            index: any(named: 'index'),
            enabled: any(named: 'enabled'),
          ),
        ).thenReturn(EngineResult.ok);
        await tapKey(tester, 'fx_pedal_power_r1a');
        verify(
          () => repository.setTrackEffectEnabled(
            channel: 0,
            index: 1,
            enabled: false,
          ),
        ).called(1);

        await tapKey(tester, 'fx_chain_turn_on');
        verify(() => repository.setTrackChainEnabled(channel: 0, enabled: true))
            .called(1);
        updates.add(_rackRig);
        await tester.pumpAndSettle();
        expect(find.text(l10n.fxChainOffHere), findsNothing);
        expect(
          tester
              .widget<Opacity>(find.byKey(const Key('fx_pedal_strip')))
              .opacity,
          1,
        );
      });

      testWidgets('the effect editor shows the power and the band, and turns '
          'the effects on from its header', (tester) async {
        final updates = await openOff(tester, _rig, 'fx_card_t3');
        final l10n = l10nOf(tester);

        expect(find.byType(FxEffectEditor), findsOneWidget);
        expect(find.text(l10n.fxChainOffHere), findsOneWidget);
        expect(
          tester
              .widget<Opacity>(find.byKey(const Key('fx_effect_parameters')))
              .opacity,
          lessThan(1),
        );

        await tapKey(tester, 'fx_chain_power_on');
        verify(() => repository.setTrackChainEnabled(channel: 0, enabled: true))
            .called(1);
        updates.add(_rig);
        await tester.pumpAndSettle();
        expect(find.text(l10n.fxChainOffHere), findsNothing);
      });
    });
  });
}
