import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/control_rig_reader.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_fx_view.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

class _Repository extends Mock implements LooperRepository;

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

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpApp(
      RepositoryProvider<LooperRepository>.value(
        value: repository,
        child: MultiBlocProvider(
          providers: [
            BlocProvider<ControlCubit>.value(value: control),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<TracksCubit>.value(value: tracks),
          ],
          child: const Scaffold(body: FootFxView()),
        ),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));

  Finder within(PedalButton button, String text) =>
      find.descendant(of: pedal(button), matching: find.text(text));

  testWidgets('a pedal bound to a chain on another stage names that chain '
      'and stage, never a blank cell (#884)', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([bind(PedalButton.track1, input2)]),
        fxSwitches: const {PedalButton.track1: (lit: true, stale: false)},
      ),
    );
    await pump(tester);
    expect(within(PedalButton.track1, 'Reverb'), findsOneWidget);
    expect(
      within(PedalButton.track1, 'Bound to Reverb: toggles it.'),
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
        fxSwitches: const {PedalButton.track2: (lit: false, stale: false)},
      ),
    );
    await pump(tester);
    // An empty lane chain falls back to the binding's own label.
    expect(within(PedalButton.track2, 'TRACK 2 lane 1 chain'), findsOneWidget);
    expect(find.textContaining('LANE 0'), findsNothing);
  });

  testWidgets('a momentary binding reads Hold, lights and highlights only '
      'while held, and a Hold target is named', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([
          bind(PedalButton.track3, master, behavior: BindingBehavior.momentary),
          bind(PedalButton.track4, input2, hold: master),
        ]),
        fxSwitches: const {
          PedalButton.track3: (lit: true, stale: false),
          PedalButton.track4: (lit: false, stale: false),
        },
      ),
    );
    await pump(tester);
    expect(within(PedalButton.track3, 'Delay'), findsOneWidget);
    expect(
      within(PedalButton.track3, 'Bound to Delay: on while held.'),
      findsOneWidget,
    );
    expect(within(PedalButton.track4, 'Reverb'), findsOneWidget);
    expect(within(PedalButton.track4, 'Delay'), findsOneWidget);
  });

  testWidgets('a stale binding reads Target missing and still takes the '
      'stomp, which is refused with a notice', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([bind(PedalButton.undo, master)]),
        fxSwitches: const {PedalButton.undo: (lit: false, stale: true)},
      ),
    );
    await pump(tester);
    expect(within(PedalButton.undo, 'Target missing'), findsOneWidget);
    await tester.tap(pedal(PedalButton.undo));
    await tester.pump();
    verify(() => control.footFxPressed(PedalButton.undo, any())).called(1);
  });

  testWidgets('bound Rec/Play and Stop act; unbound Undo and Clear are '
      'dimmed and admit no contact', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([
          bind(PedalButton.recPlay, master),
          bind(PedalButton.stop, input2),
        ]),
        fxSwitches: const {
          PedalButton.recPlay: (lit: true, stale: false),
          PedalButton.stop: (lit: false, stale: false),
        },
      ),
    );
    await pump(tester);
    expect(within(PedalButton.recPlay, 'Delay'), findsOneWidget);
    expect(within(PedalButton.stop, 'Reverb'), findsOneWidget);
    for (final button in [PedalButton.recPlay, PedalButton.stop]) {
      await tester.tap(pedal(button));
      await tester.pump();
      verify(() => control.footFxPressed(button, any())).called(1);
    }
    // Unbound, they do nothing here: their slots stay empty.
    expect(pedal(PedalButton.undo), findsNothing);
    expect(pedal(PedalButton.clear), findsNothing);
  });

  testWidgets('unbound track switches name their own chain and light with '
      'it', (tester) async {
    given(const ControlState(mode: InteractionMode.fx));
    await pump(tester);
    // Track 1: no chain, no card; its pedal has nothing to turn.
    expect(
      within(PedalButton.track1, 'No effects on this track yet.'),
      findsOneWidget,
    );
    await tester.tap(pedal(PedalButton.track1));
    verifyNever(() => control.footFxPressed(PedalButton.track1, any()));
    expect(within(PedalButton.track3, 'Filter'), findsOneWidget);
    expect(within(PedalButton.track3, 'TRACK 3 chain off'), findsOneWidget);
    expect(
      within(
        PedalButton.track3,
        "Not bound: the pedal turns the track's chain on and off.",
      ),
      findsOneWidget,
    );
  });

  testWidgets('a chain longer than the board lists two effects and how many '
      'more it holds', (tester) async {
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: LooperState(
        tracks: [
          Track(
            effects: [
              BuiltInEffect(type: TrackEffectType.drive),
              BuiltInEffect(type: TrackEffectType.filter),
              BuiltInEffect(type: TrackEffectType.delay),
              BuiltInEffect(type: TrackEffectType.reverb),
            ],
          ),
          Track(
            channel: 1,
            effects: [
              BuiltInEffect(type: TrackEffectType.drive),
              BuiltInEffect(type: TrackEffectType.filter),
              BuiltInEffect(type: TrackEffectType.delay),
            ],
          ),
        ],
      ),
    );
    given(const ControlState(mode: InteractionMode.fx));
    await pump(tester);
    expect(within(PedalButton.track1, 'Drive'), findsOneWidget);
    expect(within(PedalButton.track1, 'Filter'), findsOneWidget);
    expect(within(PedalButton.track1, 'Delay'), findsNothing);
    expect(within(PedalButton.track1, '+2 more'), findsOneWidget);
    // Three fit as drawn.
    expect(within(PedalButton.track2, 'Delay'), findsOneWidget);
    expect(
      find.descendant(
        of: pedal(PedalButton.track2),
        matching: find.byKey(const Key('foot_fx_more')),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('MODE is Exit and the columns follow the bank', (tester) async {
    given(const ControlState(mode: InteractionMode.fx, activeBank: 1));
    await pump(tester);
    expect(within(PedalButton.mode, 'Exit'), findsOneWidget);
    expect(find.text('TRACK 5'), findsOneWidget);
  });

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

  testWidgets('a chain of one rack reads as the rack; a slot target as its '
      'effect; a chain of several racks as its label', (tester) async {
    const funk = FxRack(id: 'r1', name: 'Funk Wah');
    const ballad = FxRack(id: 'r2', name: 'Ballad');
    const slot = FxSlotTarget(
      address: FxAddress(stage: FxStage.input, index: 1),
      slotId: 'drive',
    );
    when(() => repository.monitorEffects(1)).thenReturn([
      BuiltInEffect(type: TrackEffectType.filter, rack: funk),
      BuiltInEffect(type: TrackEffectType.drive, rack: funk, slotId: 'drive'),
    ]);
    when(() => repository.outputEffects(0)).thenReturn([
      BuiltInEffect(type: TrackEffectType.filter, rack: funk),
      BuiltInEffect(type: TrackEffectType.reverb, rack: ballad),
    ]);
    given(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([
          bind(PedalButton.track1, input2),
          bind(PedalButton.track2, slot),
          bind(PedalButton.track3, master),
          bind(PedalButton.clear, master),
        ]),
      ),
    );
    await pump(tester);
    expect(within(PedalButton.track1, 'Funk Wah'), findsOneWidget);
    expect(within(PedalButton.track2, 'Drive'), findsOneWidget);
    // A chain of several racks: the binding's label, on a column and on
    // Clear alike.
    expect(
      within(
        PedalButton.track3,
        bindingTargetLabel(
          lookupAppLocalizations(const Locale('en')),
          const [],
          master,
        ),
      ),
      findsOneWidget,
    );
    expect(
      within(
        PedalButton.clear,
        bindingTargetLabel(
          lookupAppLocalizations(const Locale('en')),
          const [],
          master,
        ),
      ),
      findsOneWidget,
    );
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
      ),
    );
    await pump(tester);
    expect(within(PedalButton.track2, 'Distortion'), findsOneWidget);
    expect(within(PedalButton.track2, 'Overdrive'), findsNothing);
  });

  test('the projection reads the published switch values', () {
    final pedals = projectFootFx(
      ControlState(
        mode: InteractionMode.fx,
        globalBindings: PedalBindingSet([bind(PedalButton.clear, master)]),
        fxSwitches: const {PedalButton.clear: (lit: true, stale: false)},
      ),
      const LooperState(),
      chainAt: (_) => null,
    );
    expect(pedals[PedalButton.clear].role, FootFxRole.binding);
    expect(pedals[PedalButton.clear].lit, isTrue);
    expect(pedals[PedalButton.stop].role, FootFxRole.inert);
    expect(pedals[PedalButton.stop].available, isFalse);
    expect(pedals[PedalButton.mode].role, FootFxRole.exit);
    // A track the engine does not expose has nothing behind its switch.
    expect(pedals[PedalButton.track1].available, isFalse);
  });
}
