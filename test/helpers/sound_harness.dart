import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/backing/model/backing_mix.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/cubit/fade_durations_cubit.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/view/sound/board/board_pedals.dart';
import 'package:segno/looper/view/sound/sound_page.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import 'helpers.dart';
import 'test_log.dart';
import 'text_fit.dart';

class MockSoundBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class MockSoundRepository extends Mock implements LooperRepository;

class _MockControlCubit extends MockCubit<ControlState> implements ControlCubit;

class MockSoundTempo extends MockCubit<TempoState> implements TempoCubit;

class MockSoundBacking extends MockCubit<BackingMixState>
    implements BackingMixCubit;

/// An effect of [type] in slot [slot].
BuiltInEffect soundFx(
  String slot,
  TrackEffectType type, {
  bool enabled = true,
}) => BuiltInEffect(type: type, slotId: slot, enabled: enabled);

Track _track(
  int channel,
  int input, {
  TrackState state = TrackState.playing,
  bool muted = false,
  double volume = 1,
  List<TrackEffect> effects = const [],
  bool chainOn = true,
  int outputMask = 0x3,
}) => Track(
  channel: channel,
  state: state,
  lengthFrames: state == TrackState.empty ? 0 : 48000,
  muted: muted,
  volume: volume,
  effects: effects,
  chainEnabled: chainOn,
  lanes: [
    Lane(
      inputChannel: input,
      outputMask: outputMask,
      lengthFrames: state == TrackState.empty ? 0 : 48000,
    ),
  ],
);

/// The Sound page's plain rig: a guitar on input 1, a mic on 2 and a synth on
/// the pair 3-4; six tracks with sound and two empty; two outputs.
LooperState soundBoardRig({
  int inputChannels = 4,
  int outputChannels = 4,
  int instruments = 0,
  bool chainOn = true,
  List<TrackEffect> more = const [],
  TrackState seventh = TrackState.empty,
}) => LooperState(
  tracks: [
    _track(0, 0, effects: [soundFx('g1', TrackEffectType.drive)]),
    _track(
      1,
      2,
      volume: 1.4,
      outputMask: 0xF,
      chainOn: chainOn,
      effects: [
        soundFx('d1', TrackEffectType.delay),
        soundFx('r1', TrackEffectType.reverb),
        soundFx('f1', TrackEffectType.filter, enabled: false),
        soundFx('t1', TrackEffectType.tremolo, enabled: false),
        ...more,
      ],
    ),
    _track(2, 1, state: TrackState.stopped),
    _track(
      3,
      1,
      effects: [soundFx('v1', TrackEffectType.reverb)],
      chainOn: false,
    ),
    _track(4, 2, effects: [soundFx('k1', TrackEffectType.delay)]),
    _track(5, 1, muted: true),
    _track(6, 0, state: seventh),
    _track(7, 0, state: TrackState.empty),
  ],
  inputSetup: InputSetup(pairs: const {2: 0}),
  liveSources: [
    for (var i = 0; i < instruments; i++)
      LiveSource.instrument(
        slot: i,
        instrument: 'piano$i',
        name: 'Piano ${i + 1}',
      ),
  ],
  status: EngineStatus(
    isConnected: true,
    devicePresent: true,
    deviceName: 'Scarlett 18i20',
    inputChannels: inputChannels,
    outputChannels: outputChannels,
  ),
  outputBusCount: outputChannels ~/ 2,
  transport: const TransportState(tempoBpm: 84),
);

/// The catalogue's pedal [name] in slot [slot].
BuiltInEffect soundPedal(String slot, String name, {bool enabled = true}) =>
    fxLoneModule(
      name,
      placement: FxPlacement.post,
    )!.copyWith(slotId: slot, enabled: enabled);

/// The picture of pedal [id] where it stands.
Finder soundPedalArt(String id) => find.descendant(
  of: find.byKey(ValueKey(('board_pedal', id))),
  matching: find.byType(BoardPedalArt),
);

/// A rig for the board: track 1 a guitar through its own pedals and one of
/// the track's; track 2 eight pedals on one input; track 3 two inputs into
/// one shared pedal; track 4 seven inputs into two; track 5 empty and
/// recording the guitar and the mic; the rest empty.
LooperState soundPedalRig({int inputChannels = 8}) => LooperState(
  tracks: [
    _takes(
      0,
      [
        (0, ['Compressor', 'Overdrive']),
      ],
      shared: ['Reverb'],
    ),
    _takes(
      1,
      [
        (0, [for (final kind in PedalKind.values) kind.pedals.first, 'Delay']),
      ],
      shared: ['Chorus'],
    ),
    _takes(
      2,
      [
        (0, ['Overdrive', 'Chorus']),
        (1, ['Compressor']),
      ],
      shared: ['Reverb'],
    ),
    _takes(
      3,
      [
        for (var i = 0; i < 7; i++) (i, i == 0 ? ['Amp', 'Four-band EQ'] : []),
      ],
      shared: ['Delay', 'Reverb'],
    ),
    const Track(
      channel: 4,
      lanes: [Lane(inputChannel: 0), Lane(inputChannel: 1)],
    ),
    for (var i = 5; i < 8; i++)
      Track(channel: i, lanes: const [Lane(inputChannel: 2)]),
  ],
  status: EngineStatus(
    isConnected: true,
    devicePresent: true,
    deviceName: 'Scarlett 18i20',
    inputChannels: inputChannels,
    outputChannels: 4,
  ),
  outputBusCount: 2,
  transport: const TransportState(tempoBpm: 84),
);

Track _takes(
  int channel,
  List<(int, List<String>)> inputs, {
  List<String> shared = const [],
}) => Track(
  channel: channel,
  state: TrackState.playing,
  lengthFrames: 48000,
  effects: [for (final name in shared) soundPedal('t$channel $name', name)],
  lanes: [
    for (final (input, pedals) in inputs)
      Lane(
        inputChannel: input,
        lengthFrames: 48000,
        effects: [
          for (final (i, name) in pedals.indexed)
            soundPedal('t$channel-$input $i $name', name, enabled: i != 1),
        ],
      ),
  ],
);

/// Mounts the Sound page over a mocked engine showing one [LooperState].
class SoundHarness {
  /// Creates a [SoundHarness], with every repository read stubbed.
  new() {
    registerFallbackValue(const FxAddress(stage: FxStage.track));
    registerFallbackValue(<FxAddress, List<TrackEffect>>{});
    registerFallbackValue(<FxAddress, bool>{});
    when(() => repository.looperState)
        .thenAnswer((_) => const Stream<LooperState>.empty());
    when(() => repository.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => repository.mixChanges).thenAnswer((_) => const Stream.empty());
    when(() => repository.rigReplaced).thenAnswer((_) => const Stream.empty());
    when(() => repository.fxReplayConfirmed).thenAnswer(
      (_) => const Stream<({int mixGeneration, int sessionRevision})>.empty(),
    );
    when(() => repository.meters).thenReturn(
      const MeterLevels(
        inputPeaks: [0.5, 0.15, 0.3, 0.3],
        outputPeaks: [0.5, 0.45, 0.16, 0.18],
        tracks: [
          TrackLevels(peak: 0.25),
          TrackLevels(peak: 0.42),
          TrackLevels.silent,
          TrackLevels(peak: 0.07),
          TrackLevels(peak: 0.03),
          TrackLevels(peak: 0.01),
        ],
      ),
    );
    when(() => repository.meterLevels)
        .thenAnswer((_) => const Stream<MeterLevels>.empty());
    when(() => repository.mixGeneration).thenReturn(0);
    when(() => repository.sessionRevision).thenReturn(0);
    when(repository.readInterfaceInputs).thenAnswer(
      (_) async => const InterfaceInputs(
        status: InterfaceInputsStatus.controls,
        phantomSwitches: [PhantomSwitch(firstInput: 1, lastInput: 1, on: true)],
      ),
    );
    when(() => repository.laneCount(any())).thenReturn(1);
    when(() => repository.monitorChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => repository.monitorParamChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => repository.monitorEffects(any())).thenReturn(const []);
    when(() => repository.monitorChainEnabled(any())).thenReturn(true);
    when(() => repository.trackEffects(any())).thenReturn(const []);
    when(() => repository.fxRoomNs).thenReturn(1 << 40);
    when(() => repository.fxChainHeld(any())).thenReturn(false);
    when(() => repository.fxHeldChainFits(any())).thenReturn(true);
    when(
      () => repository.fxGrowthNs(
        any(),
        chainSwitches: any(named: 'chainSwitches'),
      ),
    ).thenReturn(0);
    when(repository.allMonitors).thenReturn({
      0: InputMonitor(
        input: 0,
        mode: MonitorMode.on,
        effects: [soundFx('m1', TrackEffectType.drive)],
      ),
      1: const InputMonitor(input: 1, mode: MonitorMode.auto),
      2: const InputMonitor(input: 2, outputMask: 0xC),
    });
  }

  final MockSoundBloc bloc = MockSoundBloc();
  final MockSoundRepository repository = MockSoundRepository();
  final SettingsRepository settings = SettingsRepository(
    store: FakeKeyValueStore(),
  );
  final MockSoundTempo tempo = MockSoundTempo();
  final MockSoundBacking backing = MockSoundBacking();
  late MonitorCubit monitors;

  /// The rig's later states.
  final StreamController<LooperState> changes = StreamController.broadcast();

  /// Shows [page] on [rig], named as the board names it. Nothing moves by
  /// itself unless [moving]: the light on the cables never stops.
  Future<void> pump(
    WidgetTester tester, {
    required LooperState rig,
    SoundPage page = const SoundPage(),
    int cursor = 1,
    Locale? locale,
    bool largeText = false,
    bool named = true,
    FxCatalogue catalogue = FxCatalogue.empty,
    bool moving = false,
  }) async {
    if (!moving) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
    }
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(changes.close);
    when(() => repository.state).thenReturn(rig);
    when(() => repository.inputSetup).thenReturn(rig.inputSetup);
    whenListen(bloc, changes.stream, initialState: rig);
    final fade = FadeSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
      blocked: () => false,
      sessionBlocked: () => false,
    );
    await fade.load();
    final persistence = FxChainPersistence(looper: repository);
    final inputs = InputsCubit(repository: repository, settings: settings);
    final outputs = OutputsCubit(repository: repository, settings: settings);
    monitors = MonitorCubit(
      fxPersistence: persistence,
      repository: repository,
      settings: settings,
      mixSettings: testMixSettings(repository, settings: settings),
    )..projectFromRepository();
    final tracks = TracksCubit(settings: settings);
    final fades = FadeDurationsCubit(settings: fade);
    final presets = FxPresetsCubit(settings: settings);
    final catalogues = FxCatalogueCubit(
      repository: TestFxCatalogue(loaded: catalogue),
      log: silentLog,
    )..load();
    for (final cubit in <BlocBase<Object?>>[
      inputs,
      outputs,
      monitors,
      tracks,
      fades,
      presets,
      catalogues,
    ]) {
      addTearDown(() => unawaited(cubit.close()));
    }
    if (named) {
      for (final (i, name) in ['Guitar', 'Vocal mic', 'Synth'].indexed) {
        await inputs.rename(i, name);
      }
      await outputs.rename(0, 'Main');
      await outputs.rename(1, 'Monitor');
      for (final (i, name) in [
        'GUITAR',
        'BOOM',
        'RC20',
        'VOX',
        'KEYS',
        'SHAKER',
      ].indexed) {
        await tracks.rename(i, name);
      }
    }
    final control = _MockControlCubit();
    when(() => control.state).thenReturn(ControlState(cursor: cursor));
    when(() => tempo.state)
        .thenReturn(const TempoState(bpm: 84, clickOutputMask: 0xC));
    when(() => backing.state)
        .thenReturn(const BackingMixState(mix: BackingMix(outputMask: 0x3)));
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<LooperRepository>.value(value: repository),
          RepositoryProvider<SettingsRepository>.value(value: settings),
          RepositoryProvider<FadeSettings>.value(value: fade),
          RepositoryProvider<FxChainPersistence>.value(value: persistence),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<LooperBloc>.value(value: bloc),
            BlocProvider.value(value: inputs),
            BlocProvider.value(value: outputs),
            BlocProvider.value(value: monitors),
            BlocProvider.value(value: tracks),
            BlocProvider.value(value: fades),
            BlocProvider.value(value: presets),
            BlocProvider.value(value: catalogues),
            BlocProvider<ControlCubit>.value(value: control),
            BlocProvider<TempoCubit>.value(value: tempo),
            BlocProvider<BackingMixCubit>.value(value: backing),
          ],
          child: textSized(
            large: largeText,
            MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: locale,
              theme: AppTheme.neon,
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: page,
            ),
          ),
        ),
      ),
    );
    if (moving) {
      await tester.pump(const Duration(seconds: 1));
    } else {
      await tester.pumpAndSettle();
    }
  }
}
