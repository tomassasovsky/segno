import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/control/binding/control_rig_reader.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_fx_view.dart';
import 'package:segno/looper/view/foot_hold_card.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/theme/small_text_scaler.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

class _Monitor extends MockCubit<MonitorState> implements MonitorCubit;

class _Inputs extends MockCubit<InputsState> implements InputsCubit;

class _Repository extends Mock implements LooperRepository;

const FxSwitchReading _stale = (
  lit: false,
  stale: true,
  press: null,
  hold: null,
);

/// A bound switch whose press target is [on] and, when it is, heard unless
/// [sounds] says otherwise.
FxSwitchReading _reading(bool on, {bool? sounds, bool? holdOn}) => (
  lit: sounds ?? on,
  stale: false,
  press: (on: on, sounds: sounds ?? on),
  hold: holdOn == null ? null : (on: holdOn, sounds: holdOn),
);

/// The FX face (pen 10/03 `noDGu`, `ri60q`; #1229, #884, #873).
void main() {
  late _Control control;
  late _Looper looper;
  late _Tracks tracks;
  late _Repository repository;

  const input2 = FxChainTarget(FxAddress(stage: FxStage.input, index: 1));
  const lane = FxChainTarget(FxAddress(stage: FxStage.loop, index: 1, lane: 0));
  const master = FxChainTarget(FxAddress(stage: FxStage.output));

  PedalBinding bind(
    PedalButton button,
    FxBindingTarget target, {
    int? bank,
    BindingBehavior behavior = BindingBehavior.toggle,
    FxBindingTarget? hold,
  }) => PedalBinding(
    key: PedalBindingKey(
      button: button,
      bank: PedalBindingKey.isBankKeyed(button) ? bank ?? 0 : null,
    ),
    target: target.canonicalString(),
    behavior: behavior,
    holdTarget: hold?.canonicalString(),
  );

  setUpAll(() => registerFallbackValue(Object()));

  setUp(() {
    control = _Control();
    looper = _Looper();
    tracks = _Tracks();
    repository = _Repository();
    for (final button in PedalButton.values) {
      when(() => control.footFxPressed(button, any())).thenReturn(null);
    }
    // Input 2 carries a reverb; the lane chain exists but is empty; the
    // master output carries a delay.
    when(() => repository.inputChainRests(any())).thenReturn(false);
    when(repository.allMonitors).thenReturn({
      1: InputMonitor(
        input: 1,
        effects: [BuiltInEffect(type: TrackEffectType.reverb)],
      ),
    });
    when(() => repository.monitorEffects(1))
        .thenReturn([BuiltInEffect(type: TrackEffectType.reverb)]);
    when(repository.allLaneChains)
        .thenReturn(const {(1, 0): FxChainEnvelope()});
    when(() => repository.laneEffects(1, 0)).thenReturn(const []);
    when(repository.allTrackChains).thenReturn(const {});
    when(() => repository.state)
        .thenReturn(const LooperState(outputBusCount: 1));
    when(() => repository.outputEffects(0))
        .thenReturn([BuiltInEffect(type: TrackEffectType.delay)]);
    when(() => repository.allTracksEffects).thenReturn(const []);
    when(() => repository.inputSetup).thenReturn(const InputSetup.empty());
    when(() => repository.mixSettingsSnapshot)
        .thenReturn(MixSettingsSnapshot());
    when(() => repository.masterGain).thenReturn(1);
    when(() => repository.meters).thenReturn(const MeterLevels());
    when(() => repository.meterLevels)
        .thenAnswer((_) => const Stream<MeterLevels>.empty());
    when(() => repository.playhead).thenReturn(const Playhead());
    when(() => repository.playheads)
        .thenAnswer((_) => const Stream<Playhead>.empty());
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: LooperState(
        outputBusCount: 1,
        outputChains: {
          0: FxChainEnvelope(
            entries: [BuiltInEffect(type: TrackEffectType.delay)],
          ),
        },
        tracks: [
          // Track 1 has no chain of its own: a pedal bound elsewhere must
          // never read blank because of it (#884).
          const Track(state: TrackState.playing, lengthFrames: 48000),
          const Track(channel: 1),
          Track(
            channel: 2,
            effects: [BuiltInEffect(type: TrackEffectType.filter)],
          ),
          const Track(channel: 3, chainEnabled: false),
        ],
      ),
    );
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: []),
    );
  });

  /// [state], with the rig ControlCubit reads from [repository] as it is
  /// stubbed now.
  void given(ControlState state) => whenListen(
    control,
    const Stream<ControlState>.empty(),
    initialState: state.copyWith(rig: readControlRig(repository)),
  );

  Future<void> pump(
    WidgetTester tester, {
    bool inputOn = true,
    bool largeText = false,
    Map<int, String> inputNames = const {},
  }) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final inputs = _Inputs();
    whenListen(
      inputs,
      const Stream<InputsState>.empty(),
      initialState: InputsState(names: inputNames),
    );
    final monitor = _Monitor();
    whenListen(
      monitor,
      const Stream<MonitorState>.empty(),
      initialState: MonitorState(
        inputs: {
          1: InputMonitor(
            input: 1,
            effects: repository.monitorEffects(1),
            chainEnabled: inputOn,
          ),
        },
      ),
    );
    await tester.pumpApp(
      RepositoryProvider<LooperRepository>.value(
        value: repository,
        child: MultiBlocProvider(
          providers: [
            BlocProvider<ControlCubit>.value(value: control),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<TracksCubit>.value(value: tracks),
            BlocProvider<MonitorCubit>.value(value: monitor),
            BlocProvider<InputsCubit>.value(value: inputs),
          ],
          // Under the band, as on the stage.
          child: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: largeText ? const SmallTextScaler() : null,
              ),
              child: const Scaffold(
                body: Padding(
                  padding: EdgeInsets.only(top: 112),
                  child: FootFxView(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));

  Finder within(PedalButton button, String text) =>
      find.descendant(of: pedal(button), matching: find.text(text));

  /// [button]'s card says [name] and [state], and nothing else but a HOLD tag.
  void expectCard(
    WidgetTester tester,
    PedalButton button,
    String name,
    String state, {
    bool held = false,
  }) {
    final card = find.descendant(
      of: pedal(button),
      matching: find.byType(FootSwitchedCard),
    );
    final switched = tester.widget<FootSwitchedCard>(card).switched;
    expect((switched.name, switched.state, switched.held), (name, state, held));
  }

  testWidgets('a pedal bound to a chain on another stage names that chain '
      'and stage, never a blank cell (#884)', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([bind(PedalButton.track1, input2)]),
        fxSwitches: {PedalButton.track1: _reading(true)},
      ),
    );
    await pump(tester);
    expectCard(tester, PedalButton.track1, 'Input 2 chain', 'On');
    // The column lists that chain, under its name, and not the track's own.
    expect(within(PedalButton.track1, 'Input 2 chain'), findsNWidgets(2));
    expect(within(PedalButton.track1, 'Reverb'), findsOneWidget);
    expect(within(PedalButton.track1, 'No effects'), findsNothing);
    // A screen reader still hears what a press does.
    expect(
      find.bySemanticsLabel(RegExp('Turn Input 2 chain off')),
      findsOneWidget,
    );
  });

  testWidgets('a lane target is named 1-based with its track (#873)', (
    tester,
  ) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([bind(PedalButton.track2, lane)]),
        fxSwitches: {PedalButton.track2: _reading(false)},
      ),
    );
    await pump(tester);
    expectCard(tester, PedalButton.track2, 'TRACK 2 lane 1 chain', 'Off');
    expect(within(PedalButton.track2, 'No effects'), findsOneWidget);
    expect(find.textContaining('LANE 0'), findsNothing);
  });

  testWidgets('a held-only binding says so and shows its state, and a hold '
      'names its own next action', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([
          bind(PedalButton.track3, master, behavior: BindingBehavior.momentary),
          bind(PedalButton.track4, input2, hold: master),
        ]),
        fxSwitches: {
          PedalButton.track3: _reading(true),
          PedalButton.track4: _reading(false, holdOn: true),
        },
      ),
    );
    await pump(tester);
    expectCard(tester, PedalButton.track3, 'Output 1 chain', 'On', held: true);
    expect(within(PedalButton.track3, 'HOLD'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('Hold to turn Output 1 chain on')),
      findsOneWidget,
    );
    expectCard(tester, PedalButton.track4, 'Input 2 chain', 'Off');
    expect(
      within(PedalButton.track4, 'Turn Output 1 chain off'),
      findsOneWidget,
    );
  });

  testWidgets('a hold bound elsewhere shows and acts when the press has only '
      'an empty chain', (tester) async {
    const own = FxChainTarget(FxAddress(stage: FxStage.track));
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([
          bind(PedalButton.track1, own, hold: master),
        ]),
        fxSwitches: {PedalButton.track1: _reading(true, holdOn: true)},
      ),
    );
    await pump(tester);
    expect(within(PedalButton.track1, 'No effects'), findsOneWidget);
    expect(find.byKey(const Key('foot_card_track1')), findsNothing);
    final hold = within(PedalButton.track1, 'Turn Output 1 chain off');
    expect(hold, findsOneWidget);
    // At the column's foot, inside its 24 px padding and 2 px edge.
    expect(
      tester.getRect(pedal(PedalButton.track1)).bottom -
          tester
              .getRect(
                find.descendant(
                  of: pedal(PedalButton.track1),
                  matching: find.byType(FootHoldCard),
                ),
              )
              .bottom,
      26,
    );
    await tester.tap(hold);
    verify(() => control.footFxPressed(PedalButton.track1, any())).called(1);
    verify(() => control.footFxReleased(PedalButton.track1, any())).called(1);
  });

  testWidgets('a stale binding reads Target missing and still takes the '
      'stomp, which is refused with a notice', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([bind(PedalButton.clear, master)]),
        fxSwitches: const {PedalButton.clear: _stale},
      ),
    );
    await pump(tester);
    expect(within(PedalButton.clear, 'Target missing'), findsOneWidget);
    await tester.tap(pedal(PedalButton.clear));
    await tester.pump();
    verify(() => control.footFxPressed(PedalButton.clear, any())).called(1);
  });

  testWidgets('a bound Clear acts; Rec/Play, Stop and Undo keep their jobs '
      'and their slots stay empty, as in Tracks', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([bind(PedalButton.clear, master)]),
        fxSwitches: {PedalButton.clear: _reading(true)},
      ),
    );
    await pump(tester);
    expectCard(tester, PedalButton.clear, 'Output 1 chain', 'On');
    expect(within(PedalButton.clear, 'CLEAR'), findsOneWidget);
    await tester.tap(pedal(PedalButton.clear));
    await tester.pump();
    verify(() => control.footFxPressed(PedalButton.clear, any())).called(1);
    for (final button in [
      PedalButton.recPlay,
      PedalButton.stop,
      PedalButton.undo,
    ]) {
      expect(pedal(button), findsNothing);
    }
  });

  testWidgets('a long name on Clear is whole with Large text', (tester) async {
    const long = FxRack(id: 'r1', name: 'Cathedral of a thousand echoes');
    when(() => repository.outputEffects(0))
        .thenReturn([BuiltInEffect(type: TrackEffectType.delay, rack: long)]);
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([
          bind(
            PedalButton.clear,
            const FxRackTarget(
              address: FxAddress(stage: FxStage.output),
              rackId: 'r1',
            ),
          ),
        ]),
        fxSwitches: {PedalButton.clear: _reading(true)},
      ),
    );
    await pump(tester, largeText: true);
    final name = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: within(PedalButton.clear, long.name),
        matching: find.byType(RichText),
      ),
    );
    expect(name.didExceedMaxLines, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a column lists its chain, and its card says whether it is '
      'on (FootFxStates)', (tester) async {
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: LooperState(
        tracks: [
          const Track(),
          const Track(channel: 1),
          Track(
            channel: 2,
            effects: [
              BuiltInEffect(type: TrackEffectType.delay),
              BuiltInEffect(type: TrackEffectType.tremolo, enabled: false),
            ],
          ),
          Track(
            channel: 3,
            chainEnabled: false,
            effects: [BuiltInEffect(type: TrackEffectType.echo)],
          ),
        ],
      ),
    );
    given(const ControlState(mode: InteractionMode.fx));
    await pump(tester);
    // Track 1: no chain, no card; its pedal has nothing to turn.
    expect(within(PedalButton.track1, 'No effects'), findsOneWidget);
    expect(within(PedalButton.track1, 'This track’s chain'), findsNothing);
    expect(find.byKey(const Key('foot_card_track1')), findsNothing);
    await tester.tap(pedal(PedalButton.track1));
    verifyNever(() => control.footFxPressed(PedalButton.track1, any()));
    expect(within(PedalButton.track3, 'This track’s chain'), findsOneWidget);
    expectCard(tester, PedalButton.track3, 'Chain', 'On');
    // Only the effect that is off reads Off.
    expect(within(PedalButton.track3, 'Off'), findsOneWidget);
    expectCard(tester, PedalButton.track4, 'Chain', 'Off');
    // The card alone says Off: the effect's own switch is on.
    expect(within(PedalButton.track4, 'Off'), findsOneWidget);
  });

  testWidgets('a column whose chain is held off for room reads off', (
    tester,
  ) async {
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: LooperState(
        tracks: [
          Track(effects: [BuiltInEffect(type: TrackEffectType.delay)]),
        ],
        fxHeld: {const FxAddress(stage: FxStage.track)},
      ),
    );
    given(const ControlState(mode: InteractionMode.fx));
    await pump(tester);
    // Its own switch is still on, but a press asks for on.
    expectCard(tester, PedalButton.track1, 'Chain', 'Off');
    expect(within(PedalButton.track1, 'On'), findsNothing);
  });

  testWidgets('a pedal on one effect of its own track names the effect; its '
      'row shows the state', (tester) async {
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: LooperState(
        tracks: [
          Track(
            effects: [
              BuiltInEffect(
                type: TrackEffectType.filter,
                slotId: 'f',
                enabled: false,
              ),
            ],
          ),
        ],
      ),
    );
    const slot = FxSlotTarget(
      address: FxAddress(stage: FxStage.track),
      slotId: 'f',
    );
    when(repository.allTrackChains).thenReturn(const {0: FxChainEnvelope()});
    when(() => repository.trackEffects(0)).thenReturn([
      BuiltInEffect(type: TrackEffectType.filter, slotId: 'f', enabled: false),
    ]);
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([bind(PedalButton.track1, slot)]),
        fxSwitches: {PedalButton.track1: _reading(false)},
      ),
    );
    await pump(tester);
    expectCard(tester, PedalButton.track1, 'Filter', 'Off');
    expect(within(PedalButton.track1, 'This track’s chain'), findsOneWidget);
  });

  testWidgets('an effect that is on in a chain that is off reads as the '
      'chain on its card', (tester) async {
    const slot = FxSlotTarget(
      address: FxAddress(stage: FxStage.input, index: 1),
      slotId: 'r',
    );
    when(() => repository.monitorEffects(1))
        .thenReturn([BuiltInEffect(type: TrackEffectType.reverb, slotId: 'r')]);
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([bind(PedalButton.track1, slot)]),
        fxSwitches: {PedalButton.track1: _reading(true, sounds: false)},
      ),
    );
    await pump(tester, inputOn: false);
    expectCard(tester, PedalButton.track1, 'Reverb', 'Chain off');
    expect(find.bySemanticsLabel(RegExp('Turn Reverb off')), findsOneWidget);
  });

  testWidgets('a chain longer than the column lists what fits whole and how '
      'many more it holds', (tester) async {
    List<TrackEffect> chain(int count) => [
      for (var i = 0; i < count; i++)
        BuiltInEffect(type: TrackEffectType.drive, slotId: '$i'),
    ];
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: LooperState(
        tracks: [
          Track(effects: chain(7)),
          Track(channel: 1, effects: chain(4)),
        ],
      ),
    );
    given(const ControlState(mode: InteractionMode.fx));
    await pump(tester);
    expect(within(PedalButton.track1, 'Drive'), findsNWidgets(4));
    expect(within(PedalButton.track1, '+ 3 more'), findsOneWidget);
    expect(within(PedalButton.track2, 'Drive'), findsNWidgets(4));
    expect(
      find.descendant(
        of: pedal(PedalButton.track2),
        matching: find.byKey(const Key('foot_fx_more')),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'MODE is Exit, BANK names the other tracks and the columns follow '
    'the bank',
    (tester) async {
      given(const ControlState(mode: InteractionMode.fx, activeBank: 1));
      await pump(tester);
      expect(within(PedalButton.mode, 'Exit'), findsOneWidget);
      expect(within(PedalButton.bank, 'Tracks 1–4'), findsOneWidget);
      expect(find.text('TRACK 5'), findsOneWidget);
    },
  );

  testWidgets('a cancelled contact is reported, not released', (tester) async {
    given(const ControlState(mode: InteractionMode.fx));
    await pump(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(pedal(PedalButton.track3)),
    );
    await tester.pump();
    await gesture.cancel();
    await tester.pump();
    verify(() => control.footFxCancelled(PedalButton.track3, any())).called(1);
    verifyNever(() => control.footFxReleased(PedalButton.track3, any()));
  });

  testWidgets('a rack target reads as the rack; a slot target as its '
      'effect; a chain as its place', (tester) async {
    const funk = FxRack(id: 'r1', name: 'Funk Wah');
    const address = FxAddress(stage: FxStage.input, index: 1);
    when(() => repository.monitorEffects(1)).thenReturn([
      BuiltInEffect(type: TrackEffectType.filter, rack: funk),
      BuiltInEffect(type: TrackEffectType.drive, rack: funk, slotId: 'drive'),
    ]);
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([
          bind(
            PedalButton.track1,
            const FxRackTarget(address: address, rackId: 'r1'),
          ),
          bind(
            PedalButton.track2,
            const FxSlotTarget(address: address, slotId: 'drive'),
          ),
          bind(PedalButton.track3, master),
        ]),
        fxSwitches: {
          for (final button in PedalBindingKey.trackButtons)
            button: _reading(true),
        },
      ),
    );
    await pump(tester);
    expectCard(tester, PedalButton.track1, 'Funk Wah', 'On');
    expectCard(tester, PedalButton.track2, 'Drive', 'On');
    expectCard(tester, PedalButton.track3, 'Output 1 chain', 'On');
  });

  testWidgets('a slot target on a rack pedal reads as its module, not the '
      'kind it is built on (#1750)', (tester) async {
    const grubby = FxRack(id: 'r1', name: 'Grubby');
    const slot = FxSlotTarget(
      address: FxAddress(stage: FxStage.input, index: 1),
      slotId: 'distort',
    );
    when(() => repository.monitorEffects(1)).thenReturn([
      BuiltInEffect(
        type: TrackEffectType.overdrive,
        rack: grubby,
        slotId: 'distort',
        module: 'Distortion',
      ),
      BuiltInEffect(type: TrackEffectType.lpf, rack: grubby, module: 'LPF'),
    ]);
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([bind(PedalButton.track2, slot)]),
        fxSwitches: {PedalButton.track2: _reading(true)},
      ),
    );
    await pump(tester);
    expectCard(tester, PedalButton.track2, 'Distortion', 'On');
  });

  group('Inputs (SEG-298)', () {
    void interface(int jacks, {int excluded = 0, InputSetup? setup}) =>
        whenListen(
          looper,
          const Stream<LooperState>.empty(),
          initialState: LooperState(
            status: EngineStatus(
              isConnected: jacks > 0,
              devicePresent: jacks > 0,
              inputChannels: jacks,
              excludedInputMask: excluded,
            ),
            inputSetup: setup ?? const InputSetup.empty(),
          ),
        );

    ControlState inputs({
      int page = 0,
      List<PedalBinding> assigned = const [],
      Map<PedalButton, FxSwitchReading> switches = const {},
    }) => ControlState(
      mode: InteractionMode.fx,
      footFx: FootMixerSelection(domain: FootMixerDomain.inputs, page: page),
      globalBindings: PedalBindingSet(assigned),
      fxSwitches: switches,
    );

    testWidgets('in Tracks, Bank pages the tracks and its hold names Inputs', (
      tester,
    ) async {
      given(const ControlState(mode: InteractionMode.fx));
      await pump(tester);
      expect(within(PedalButton.bank, 'Tracks 5–8'), findsOneWidget);
      expect(within(PedalButton.bank, 'Inputs'), findsOneWidget);
    });

    testWidgets('each column shows an input and its effects; one with none '
        'has a card with no words', (tester) async {
      interface(6);
      given(inputs(switches: {PedalButton.track2: _reading(true)}));
      await pump(tester, inputNames: {1: 'Voice'});
      expect(find.text('Voice'), findsOneWidget);
      expect(find.text('Input 1'), findsOneWidget);
      expect(find.text('Input 3'), findsOneWidget);
      expectCard(tester, PedalButton.track2, 'Chain', 'On');
      expect(within(PedalButton.track2, 'Reverb'), findsOneWidget);
      expect(within(PedalButton.track2, 'This input’s chain'), findsOneWidget);
      expect(find.byType(FootSwitchedCard), findsOneWidget);
      expect(find.text('No effects'), findsNWidgets(3));
      expect(within(PedalButton.bank, 'Inputs 5–6'), findsOneWidget);
      expect(within(PedalButton.bank, 'Tracks'), findsOneWidget);
    });

    testWidgets("an assigned pedal's column is called what it switches", (
      tester,
    ) async {
      interface(6);
      given(
        inputs(
          assigned: [bind(PedalButton.track3, input2)],
          switches: {
            PedalButton.track2: _reading(false),
            PedalButton.track3: _reading(false),
          },
        ),
      );
      await pump(tester, inputNames: {1: 'Voice', 2: 'Keys'}, inputOn: false);
      expectCard(tester, PedalButton.track3, 'Voice chain', 'Off');
      expectCard(tester, PedalButton.track2, 'Chain', 'Off');
      expect(find.text('Keys'), findsNothing);
      // Its header, over its effects, and on its card.
      expect(find.text('Voice chain'), findsNWidgets(3));
    });

    testWidgets("both pedals of a linked pair show the pair's effects", (
      tester,
    ) async {
      when(repository.allMonitors).thenReturn({
        0: InputMonitor(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        ),
      });
      when(() => repository.monitorEffects(0))
          .thenReturn([BuiltInEffect(type: TrackEffectType.delay)]);
      interface(2, setup: InputSetup(pairs: const {0: 0}));
      given(
        inputs(
          switches: {
            PedalButton.track1: _reading(true),
            PedalButton.track2: _reading(true),
          },
        ),
      );
      await pump(tester);
      expectCard(tester, PedalButton.track1, 'Chain', 'On');
      expectCard(tester, PedalButton.track2, 'Chain', 'On');
    });

    testWidgets('with the interface unplugged there are no inputs', (
      tester,
    ) async {
      interface(0);
      given(inputs());
      await pump(tester);
      expect(find.byType(FootSwitchedCard), findsNothing);
      expect(find.text('No effects'), findsNothing);
      expect(within(PedalButton.bank, 'No inputs available'), findsOneWidget);
    });

    test("the first page takes bank A's assignments, the second bank B's, "
        'and later pages none', () {
      final assigned = [
        bind(PedalButton.track1, input2),
        bind(PedalButton.track1, master, bank: 1),
      ];
      FxBindingTarget? given(int page) => footFxAssigned(
        inputs(page: page, assigned: assigned),
        PedalButton.track1,
      )?.decodeTarget();
      expect(given(0), input2);
      expect(given(1), master);
      expect(given(2), isNull);
    });
  });

  test("a track's effects are those its take brought and its own", () {
    final brought = BuiltInEffect(type: TrackEffectType.drive);
    final own = BuiltInEffect(type: TrackEffectType.reverb);
    FootFxPedal read({required bool lane, required bool track}) =>
        projectFootFx(
          const ControlState(mode: InteractionMode.fx),
          LooperState(
            tracks: [
              Track(
                state: TrackState.playing,
                lengthFrames: 48000,
                effects: [own],
                chainEnabled: track,
                lanes: [
                  Lane(
                    lengthFrames: 48000,
                    effects: [brought],
                    chainEnabled: lane,
                  ),
                ],
              ),
            ],
          ),
          chainAt: (_) => null,
        )[PedalButton.track1];
    expect(read(lane: true, track: true).effects, [brought, own]);
    expect(read(lane: true, track: false).press!.reading!.on, isTrue);
    expect(read(lane: false, track: false).press!.reading!.on, isFalse);
  });

  test('the projection reads the published switch values', () {
    final pedals = projectFootFx(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([bind(PedalButton.clear, master)]),
        fxSwitches: {PedalButton.clear: _reading(true)},
      ),
      const LooperState(),
      chainAt: (_) => null,
    );
    expect(pedals[PedalButton.clear].role, FootFxRole.binding);
    expect(pedals[PedalButton.clear].press!.reading!.on, isTrue);
    for (final button in [
      PedalButton.recPlay,
      PedalButton.stop,
      PedalButton.undo,
    ]) {
      expect(pedals[button].role, FootFxRole.looper);
    }
    expect(pedals[PedalButton.mode].role, FootFxRole.exit);
    // A track the engine does not expose has nothing behind its switch.
    expect(pedals[PedalButton.track1].press, isNull);
  });
}
