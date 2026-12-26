import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/backing/model/backing_mix.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/control_rig_reader.dart';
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
import 'package:segno/looper/view/sound/board/board_shelf.dart';
import 'package:segno/looper/view/sound/sound_page.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:settings_repository/settings_repository.dart';

import 'helpers.dart';
import 'test_log.dart';
import 'text_fit.dart';

class MockSoundBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class MockSoundRepository extends Mock implements LooperRepository;

/// The control's own state, taking the two changes the page makes to it.
class FakeSoundControl extends Cubit<ControlState> implements ControlCubit {
  new() : super(const ControlState());

  /// Whether the next change is refused for room.
  bool full = false;

  void _admit() {
    if (full) throw const FxReachOverBudget();
  }

  /// Puts [next] in force, as another page would.
  void put(ControlState next) => emit(next);

  @override
  Future<void> setGlobalBindings(PedalBindingSet next) async {
    if (next == state.globalBindings) return;
    _admit();
    emit(state.copyWith(globalBindings: next));
  }

  @override
  Future<void> changePedalSetup(
    PedalSetup Function(PedalSetup current) change,
  ) async {
    _admit();
    emit(state.copyWith(pedalSetup: change(state.pedalSetup)));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockSoundPedal extends MockCubit<PedalState> implements PedalCubit;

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
    (shelfPedal(name)!.entry as BuiltInEffect).copyWith(
      slotId: slot,
      enabled: enabled,
    );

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

/// Pedals the catalogue has, in the order a crowded chain here has them.
const List<String> soundCrowd = [
  'Compressor', 'Overdrive', 'Amp', 'Four-band EQ', 'Chorus', 'Delay', //
  'Reverb', 'Tremolo', 'Octaver', 'High-pass gate', 'Distortion',
  'Modulation',
  'Echo',
  'Spring reverb',
  'Parametric EQ',
  'Pitch shift',
  'Dub delay',
  'Vinyl',
  'Doubler',
  'Ambience',
];

/// A rig of boards with more pedals than one line holds: track 1 has [first]
/// on one input; track 2 two inputs with a row each; track 3 two with a long
/// chain on the first; track 4 seven inputs and ten pedals after them.
LooperState soundCrowdedRig({int first = 9}) => LooperState(
  tracks: [
    _takes(0, [
      (0, [for (var i = 0; i < first; i++) soundCrowd[i % soundCrowd.length]]),
    ]),
    _takes(
      1,
      [
        (0, ['Compressor', 'Overdrive', 'Chorus', 'Amp', 'Four-band EQ']),
        (1, ['High-pass gate', 'Compressor', 'Four-band EQ']),
      ],
      shared: ['Delay', 'Reverb'],
    ),
    _takes(
      2,
      [
        (0, soundCrowd.take(14).toList()),
        (1, ['High-pass gate', 'Compressor', 'Four-band EQ']),
      ],
      shared: ['Delay', 'Reverb'],
    ),
    _takes(3, [
      for (var i = 0; i < 7; i++)
        (
          i,
          switch (i) {
            0 => ['Amp', 'Four-band EQ', 'Overdrive'],
            1 => ['Compressor', 'Reverb'],
            _ => [],
          },
        ),
    ], shared: soundCrowd.take(10).toList()),
    for (var i = 4; i < 8; i++)
      Track(channel: i, lanes: const [Lane(inputChannel: 2)]),
  ],
  status: const EngineStatus(
    isConnected: true,
    devicePresent: true,
    deviceName: 'Scarlett 18i20',
    inputChannels: 8,
    outputChannels: 4,
  ),
  outputBusCount: 2,
  transport: const TransportState(tempoBpm: 84),
);

/// [track] with what the live input through it depends on changed.
Track soundTrackWith(
  Track track, {
  MonitorThrough? through,
  bool held = false,
  TrackState? state,
  bool muted = false,
  bool byStop = false,
  bool solo = false,
  bool pending = false,
  PendingLaunchAction? pendingLaunch,
  bool chainOn = true,
  int outputMask = 0x3,
  FadeImage fade = const FadeImage(),
  List<TrackEffect>? effects,
  List<int>? inputs,
  List<Lane>? lanes,
}) => Track(
  channel: track.channel,
  state: state ?? track.state,
  lengthFrames: track.lengthFrames,
  muted: muted,
  solo: solo,
  pending: pending,
  pendingLaunch: pendingLaunch ?? track.pendingLaunch,
  fade: fade,
  effects: effects ?? track.effects,
  chainEnabled: chainOn,
  monitorThrough: through ?? track.monitorThrough,
  monitorThroughHeld: held || track.monitorThroughHeld,
  lanes:
      lanes ??
      [
        for (final (i, input)
            in (inputs ?? [for (final lane in track.lanes) lane.inputChannel])
                .indexed)
          Lane(
            inputChannel: input,
            outputMask: outputMask,
            lengthFrames: track.lengthFrames,
            muted: muted,
            mutedByStop: muted && byStop,
            effects: track.lanes.elementAtOrNull(i)?.effects ?? const [],
          ),
      ],
);

/// [on], or [soundPedalRig], with Monitor through track at [mode] on [track],
/// and on [also] at Armed. [change] is made to [track], [other] to track
/// 2.
LooperState soundThroughRig({
  LooperState? on,
  int track = 0,
  MonitorThrough mode = MonitorThrough.armed,
  int? also,
  int? armedTrack,
  bool held = false,
  int delayFrames = 0,
  InputSetup inputSetup = const InputSetup.empty(),
  Track Function(Track track)? change,
  Track Function(Track track)? other,
}) {
  final rig = on ?? soundPedalRig();
  return LooperState(
    tracks: [
      for (final each in rig.tracks)
        if (each.channel == track)
          (change ?? (track) => track)(
            soundTrackWith(each, through: mode, held: held),
          )
        else if (each.channel == also)
          soundTrackWith(each, through: MonitorThrough.armed)
        else if (each.channel == 1 && other != null)
          other(each)
        else
          each,
    ],
    status: EngineStatus(
      isConnected: true,
      devicePresent: true,
      deviceName: 'Scarlett 18i20',
      sampleRate: 48000,
      inputChannels: 8,
      outputChannels: 4,
      fxAddedLatencyFrames: delayFrames,
    ),
    outputBusCount: 2,
    transport: rig.transport,
    inputSetup: inputSetup,
    armedTrack: armedTrack,
  );
}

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
    registerFallbackValue(MonitorThrough.off);
    when(() => repository.monitorThrough(any())).thenReturn(MonitorThrough.off);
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
    when(() => repository.bounceRevision).thenReturn(0);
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
    when(repository.allTrackChains).thenReturn(const {});
    when(repository.allLaneChains).thenReturn(const {});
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
  final FakeSoundControl control = FakeSoundControl();
  late MonitorCubit monitors;

  /// The rig's later states.
  final StreamController<LooperState> changes = StreamController.broadcast();

  /// Shows [page] on [rig], named as the board names it. Nothing moves by
  /// itself unless [moving]: the light on the cables never stops.
  Future<void> pump(
    WidgetTester tester, {
    required LooperState rig,
    Widget page = const SoundPage(),
    int cursor = 1,
    Locale? locale,
    bool largeText = false,
    bool named = true,
    String trackName = 'GUITAR',
    FxCatalogue catalogue = FxCatalogue.empty,
    bool moving = false,
    bool highContrast = false,
    Set<PedalCtrlJack> ctrl = const {},
  }) async {
    addTearDown(changes.close);
    when(() => repository.state).thenReturn(rig);
    when(() => repository.inputSetup).thenReturn(rig.inputSetup);
    whenListen(bloc, changes.stream, initialState: rig);
    monitors = await _mountSound(
      tester,
      repository: repository,
      settings: settings,
      bloc: bloc,
      control: control,
      rig: ControlRig(
        chains: {
          for (final track in rig.tracks) ...{
            FxAddress(stage: FxStage.track, index: track.channel):
                track.effects,
            for (final (lane, each) in track.lanes.indexed)
              FxAddress(stage: FxStage.loop, index: track.channel, lane: lane):
                  each.effects,
          },
        },
      ),
      ctrl: ctrl,
      tempo: tempo,
      backing: backing,
      page: page,
      cursor: cursor,
      locale: locale,
      largeText: largeText,
      named: named,
      trackName: trackName,
      catalogue: catalogue,
      moving: moving,
      highContrast: highContrast,
    );
  }
}

/// The Sound page over the app's own looper code, on a fake engine that
/// takes every edit: what the player does lands, and shows.
class LiveSound {
  final FakeAudioEngine engine = FakeAudioEngine();
  final SettingsRepository settings = SettingsRepository(
    store: FakeKeyValueStore(),
  );
  final MockSoundTempo tempo = MockSoundTempo();
  final MockSoundBacking backing = MockSoundBacking();
  final FakeSoundControl control = FakeSoundControl();
  final StreamController<void> _polls = StreamController.broadcast();
  late final LooperRepository repository = LooperRepository(
    engine: engine,
    ticker: _polls.stream,
  );
  late LooperBloc bloc;
  late MonitorCubit monitors;
  bool _moving = false;

  /// Shows [page] with these `tracks`: each one's inputs, and the pedals each
  /// goes through by itself, then the pedals of the whole track.
  Future<void> pump(
    WidgetTester tester, {
    required List<({List<(int, List<String>)> inputs, List<String> shared})>
    tracks,
    Widget page = const SoundPage(),
    FxCatalogue catalogue = FxCatalogue.empty,
    bool moving = false,
    Set<PedalCtrlJack> ctrl = const {},
  }) async {
    _moving = moving;
    le.TrackSnapshot track(
      ({List<(int, List<String>)> inputs, List<String> shared})? of,
    ) => of == null
        ? const le.TrackSnapshot.empty()
        : le.TrackSnapshot(
            state: le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: 48000,
            undoDepth: 0,
            rms: 0,
            peak: 0,
            lanes: [
              for (final (input, _) in of.inputs)
                le.LaneSnapshot(
                  inputChannel: input,
                  outputMask: 0x3,
                  volume: 1,
                  muted: false,
                  lengthFrames: 48000,
                  rms: 0,
                  peak: 0,
                ),
            ],
          );
    repository.startEngine(const EngineConfig());
    engine.nextSnapshot = engine.nextSnapshot.copyWith(
      isRunning: true,
      devicePresent: true,
      inputChannels: 8,
      outputChannels: 4,
      outputBusCount: 2,
      tracks: [for (var i = 0; i < 8; i++) track(tracks.elementAtOrNull(i))],
    );
    for (final (channel, track) in tracks.indexed) {
      repository.setLaneCount(channel: channel, count: track.inputs.length);
      for (final (lane, (input, pedals)) in track.inputs.indexed) {
        repository
          ..setLaneInput(channel: channel, lane: lane, inputChannel: input)
          ..setLaneEffects(
            channel: channel,
            lane: lane,
            effects: [
              for (final name in pedals)
                soundPedal('t$channel-$input $name', name),
            ],
          );
      }
      repository.setTrackEffects(
        channel: channel,
        effects: [
          for (final name in track.shared) soundPedal('t$channel $name', name),
        ],
      );
    }
    final persistence = FxChainPersistence(looper: repository);
    bloc = LooperBloc(
      repository: repository,
      mixSettings: testMixSettings(repository, settings: settings),
      fxPersistence: persistence,
    );
    addTearDown(() {
      unawaited(bloc.close());
      unawaited(persistence.close());
      unawaited(repository.dispose());
      unawaited(_polls.close());
    });
    monitors = await _mountSound(
      tester,
      repository: repository,
      settings: settings,
      bloc: bloc,
      persistence: persistence,
      control: control,
      rig: readControlRig(repository),
      ctrl: ctrl,
      tempo: tempo,
      backing: backing,
      page: page,
      catalogue: catalogue,
      cursor: 0,
      moving: moving,
    );
    await settle(tester);
  }

  /// Lets the engine answer once.
  void poll() => _polls.add(null);

  /// Lets the engine answer and the page follow.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      poll();
      await tester.pump(const Duration(milliseconds: 20));
    }
    if (!_moving) await tester.pumpAndSettle();
  }

  /// The pedals of input [lane] of [channel], by name, in order.
  List<String> own(int channel, int lane) =>
      _names(repository.laneEffects(channel, lane));

  /// The pedals of all of [channel], by name, in order.
  List<String> shared(int channel) => _names(repository.trackEffects(channel));

  List<String> _names(List<TrackEffect> chain) => [
    for (final fx in chain) (fx as BuiltInEffect).type.name,
  ];
}

/// Mounts [page] over [repository] and [bloc], and answers the monitors it
/// made.
Future<MonitorCubit> _mountSound(
  WidgetTester tester, {
  required LooperRepository repository,
  required SettingsRepository settings,
  required LooperBloc bloc,
  required FakeSoundControl control,
  required ControlRig rig,
  required Set<PedalCtrlJack> ctrl,
  required MockSoundTempo tempo,
  required MockSoundBacking backing,
  required Widget page,
  required int cursor,
  required FxCatalogue catalogue,
  required bool moving,
  FxChainPersistence? persistence,
  Locale? locale,
  bool largeText = false,
  bool named = true,
  String trackName = 'GUITAR',
  bool highContrast = false,
}) async {
  if (!moving) {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }
  tester.view
    ..physicalSize = const Size(1920, 1080)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fade = FadeSettings(
    log: silentLog,
    repository: repository,
    settings: settings,
    blocked: () => false,
    sessionBlocked: () => false,
  );
  await fade.load();
  final fxPersistence = persistence ?? FxChainPersistence(looper: repository);
  final inputs = InputsCubit(repository: repository, settings: settings);
  final outputs = OutputsCubit(repository: repository, settings: settings);
  final monitors = MonitorCubit(
    fxPersistence: fxPersistence,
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
      trackName,
      'BOOM',
      'RC20',
      'VOX',
      'KEYS',
      'SHAKER',
    ].indexed) {
      await tracks.rename(i, name);
    }
  }
  control.put(control.state.copyWith(cursor: cursor, rig: rig));
  addTearDown(() => unawaited(control.close()));
  final pedal = _MockSoundPedal();
  when(() => pedal.state).thenReturn(
    PedalState(
      status: PedalLinkStatus.connected,
      ctrl: {
        for (final jack in ctrl)
          PedalCtrlInput(jack, PedalCtrlContact.tip): const PedalCtrlReading(
            kind: PedalCtrlKind.switchPedal,
            value: 0,
          ),
      },
    ),
  );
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
        RepositoryProvider<FxChainPersistence>.value(value: fxPersistence),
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
          BlocProvider<PedalCubit>.value(value: pedal),
          BlocProvider<TempoCubit>.value(value: tempo),
          BlocProvider<BackingMixCubit>.value(value: backing),
          BlocProvider<NoticesCubit>(create: (_) => NoticesCubit()),
        ],
        child: textSized(
          large: largeText,
          MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: locale,
            theme: highContrast ? AppTheme.highContrast : AppTheme.neon,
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
  return monitors;
}
