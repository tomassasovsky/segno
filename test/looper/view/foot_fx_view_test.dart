import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/control_rig_reader.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/pedal_setup/pedal_hardware_face.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_fx_view.dart';
import 'package:segno/looper/view/performance_pedal.dart';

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

  /// A setup whose built-in pedals in [lists] switch their targets in FX
  /// mode, in bank A: each On, or Held when [held].
  PedalSetup pedals(
    Map<PedalButton, List<FxBindingTarget>> lists, {
    bool held = false,
  }) {
    var setup = const PedalSetup();
    for (final MapEntry(key: button, value: targets) in lists.entries) {
      setup = setup.withFxControls(
        PedalBindingKey(
          button: button,
          bank: PedalBindingKey.isBankKeyed(button) ? 0 : null,
        ),
        ExternalControls(
          activations: [
            for (final target in targets)
              ExternalActivation(
                target: target,
                condition: held ? ExternalCondition.held : ExternalCondition.on,
              ),
          ],
        ),
      );
    }
    return setup;
  }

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
      MultiBlocProvider(
        providers: [
          BlocProvider<ControlCubit>.value(value: control),
          BlocProvider<LooperBloc>.value(value: looper),
          BlocProvider<TracksCubit>.value(value: tracks),
        ],
        child: const Scaffold(body: FootFxView()),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_fx_pedal_${button.name}'));

  Finder performancePedal(PedalButton button) =>
      find.ancestor(of: pedal(button), matching: find.byType(PerformancePedal));

  Finder within(PedalButton button, String text) =>
      find.descendant(of: pedal(button), matching: find.text(text));

  Semantics pedalSemantics(WidgetTester tester, PedalButton button) => find
      .ancestor(of: pedal(button), matching: find.byType(Semantics))
      .evaluate()
      .map((element) => element.widget as Semantics)
      .firstWhere((semantics) => semantics.properties.button ?? false);

  testWidgets('a pedal on a chain on another stage names that chain and '
      'stage, never a blank cell (#884)', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        pedalSetup: pedals({
          PedalButton.track1: [input2],
        }),
        fxSwitches: const {PedalButton.track1: (lit: true, stale: false)},
      ),
    );
    await pump(tester);
    expect(find.byType(PedalHardwareFace), findsNWidgets(10));
    expect(find.text('FX'), findsOneWidget);
    expect(within(PedalButton.track1, 'Reverb'), findsOneWidget);
    expect(within(PedalButton.track1, 'Toggle'), findsOneWidget);
    expect(within(PedalButton.track1, 'Input 2'), findsOneWidget);
    expect(
      pedalSemantics(tester, PedalButton.track1).properties.selected,
      isTrue,
    );
  });

  testWidgets('a lane target is named 1-based with its track (#873)', (
    tester,
  ) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        pedalSetup: pedals({
          PedalButton.stop: [lane],
          PedalButton.track2: [lane],
        }),
      ),
    );
    await pump(tester);
    // An empty lane chain falls back to the target's own label, and on a
    // track pedal to the pedal's slot.
    expect(within(PedalButton.stop, 'TRACK 2 lane 1 chain'), findsOneWidget);
    expect(within(PedalButton.stop, 'TRACK 2 lane 1'), findsOneWidget);
    expect(within(PedalButton.track2, 'FX A2'), findsOneWidget);
    expect(within(PedalButton.track2, 'TRACK 2 lane 1'), findsOneWidget);
    expect(find.textContaining('LANE 0'), findsNothing);
  });

  testWidgets('a list of Held rows reads Hold and lights and highlights '
      'while held; a list of several names the first and counts the rest '
      '(O6)', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        pedalSetup:
            pedals({
              PedalButton.track3: [master],
            }, held: true).withFxControls(
              const PedalBindingKey(button: PedalButton.track4, bank: 0),
              ExternalControls(
                activations: const [
                  ExternalActivation(target: input2),
                  ExternalActivation(target: master),
                ],
              ),
            ),
        fxSwitches: const {
          PedalButton.track3: (lit: true, stale: false),
          PedalButton.track4: (lit: false, stale: false),
        },
      ),
    );
    await pump(tester);
    expect(within(PedalButton.track3, 'Delay'), findsOneWidget);
    expect(within(PedalButton.track3, 'Hold'), findsOneWidget);
    expect(
      pedalSemantics(tester, PedalButton.track3).properties.selected,
      isTrue,
    );
    expect(
      tester
          .widget<PerformancePedal>(performancePedal(PedalButton.track3))
          .detailHighlighted,
      isTrue,
    );
    expect(within(PedalButton.track4, 'Reverb'), findsOneWidget);
    expect(within(PedalButton.track4, 'Toggle'), findsOneWidget);
    expect(within(PedalButton.track4, '+1 more'), findsOneWidget);
    expect(
      tester
          .widget<PerformancePedal>(performancePedal(PedalButton.track4))
          .detailHighlighted,
      isFalse,
    );
  });

  testWidgets('a stale list reads Target missing and still takes the '
      'stomp, which is refused with a notice', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        pedalSetup: pedals({
          PedalButton.undo: [master],
        }),
        fxSwitches: const {PedalButton.undo: (lit: false, stale: true)},
      ),
    );
    await pump(tester);
    expect(within(PedalButton.undo, 'Target missing'), findsOneWidget);
    expect(pedalSemantics(tester, PedalButton.undo).properties.enabled, isTrue);
    await tester.tap(pedal(PedalButton.undo));
    await tester.pump();
    verify(() => control.footFxPressed(PedalButton.undo, any())).called(1);
  });

  testWidgets('Rec/Play and Stop with controls act; Undo and Clear with '
      'empty lists are dimmed and admit no contact', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        pedalSetup: pedals({
          PedalButton.recPlay: [master],
          PedalButton.stop: [input2],
        }),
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
      expect(pedalSemantics(tester, button).properties.enabled, isTrue);
      await tester.tap(pedal(button));
      await tester.pump();
      verify(() => control.footFxPressed(button, any())).called(1);
    }
    for (final (button, word) in [
      (PedalButton.undo, 'Undo'),
      (PedalButton.clear, 'Clear'),
    ]) {
      expect(within(button, word), findsOneWidget);
      expect(pedalSemantics(tester, button).properties.enabled, isFalse);
      await tester.tap(pedal(button), warnIfMissed: false);
      await tester.pump();
      verifyNever(() => control.footFxPressed(button, any()));
    }
  });

  testWidgets("a new console's track pedals name their own chain and "
      'light with it', (tester) async {
    when(repository.allTrackChains).thenReturn({
      for (var channel = 0; channel < 8; channel++)
        channel: const FxChainEnvelope(),
    });
    for (var channel = 0; channel < 8; channel++) {
      when(() => repository.trackEffects(channel)).thenReturn(
        channel == 2 ? [BuiltInEffect(type: TrackEffectType.filter)] : const [],
      );
    }
    given(
      ControlState(
        mode: InteractionMode.fx,
        pedalSetup: PedalSetup.fresh,
        fxSwitches: const {
          PedalButton.track1: (lit: true, stale: false),
          PedalButton.track2: (lit: true, stale: false),
          PedalButton.track3: (lit: true, stale: false),
          PedalButton.track4: (lit: false, stale: false),
        },
      ),
    );
    await pump(tester);
    // Track 1: an empty chain, named by bank and position as the pen does.
    expect(within(PedalButton.track1, 'FX A1'), findsOneWidget);
    expect(within(PedalButton.track1, 'TRACK 1'), findsOneWidget);
    expect(within(PedalButton.track1, 'Toggle'), findsOneWidget);
    expect(within(PedalButton.track3, 'Filter'), findsOneWidget);
    expect(
      pedalSemantics(tester, PedalButton.track3).properties.selected,
      isTrue,
    );
    expect(
      pedalSemantics(tester, PedalButton.track4).properties.selected,
      isFalse,
    );
  });

  testWidgets('MODE is Exit, Bank switches bank, and Exit in the header '
      'leaves through the same path', (tester) async {
    when(repository.allTrackChains).thenReturn({
      for (var channel = 0; channel < 8; channel++)
        channel: const FxChainEnvelope(),
    });
    when(() => repository.trackEffects(any())).thenReturn(const []);
    given(
      ControlState(
        mode: InteractionMode.fx,
        activeBank: 1,
        pedalSetup: PedalSetup.fresh,
      ),
    );
    await pump(tester);
    expect(within(PedalButton.mode, 'Exit'), findsOneWidget);
    expect(within(PedalButton.bank, 'Bank B'), findsOneWidget);
    expect(within(PedalButton.bank, 'Switch bank'), findsOneWidget);
    expect(within(PedalButton.track1, 'FX B1'), findsOneWidget);
    await tester.tap(find.byKey(const Key('foot_fx_exit')));
    verify(() => control.activateFootFxPedal(PedalButton.mode)).called(1);
  });

  testWidgets('a touch presses and releases the pedal', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        pedalSetup: pedals({
          PedalButton.track1: [input2],
        }),
      ),
    );
    await pump(tester);
    await tester.tap(pedal(PedalButton.track1));
    await tester.pump();
    verify(() => control.footFxPressed(PedalButton.track1, any())).called(1);
    verify(() => control.footFxReleased(PedalButton.track1, any())).called(1);
    verifyNever(() => control.footFxCancelled(PedalButton.track1, any()));
  });

  testWidgets('an accessible activation runs the pedal through the same '
      'path as the foot', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        pedalSetup: pedals({
          PedalButton.track1: [input2],
        }),
      ),
    );
    await pump(tester);
    final handle = tester.ensureSemantics();
    final node = tester.getSemantics(pedal(PedalButton.track1));
    tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
      node.id,
      SemanticsAction.tap,
    );
    await tester.pump();
    verify(() => control.activateFootFxPedal(PedalButton.track1)).called(1);
    verifyNever(() => control.footFxPressed(PedalButton.track1, any()));
    handle.dispose();
  });

  testWidgets('a cancelled contact is reported, not released', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.fx,
        pedalSetup: pedals({
          PedalButton.track1: [input2],
        }),
      ),
    );
    await pump(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(pedal(PedalButton.track1)),
    );
    await tester.pump();
    await gesture.cancel();
    await tester.pump();
    verify(() => control.footFxCancelled(PedalButton.track1, any())).called(1);
    verifyNever(() => control.footFxReleased(PedalButton.track1, any()));
  });

  testWidgets('a chain of one rack reads as the rack; a slot target as its '
      'effect; a chain of several racks as the pedal slot', (tester) async {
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
        pedalSetup: pedals({
          PedalButton.track1: [input2],
          PedalButton.track2: [slot],
          PedalButton.track3: [master],
          PedalButton.clear: [master],
        }),
      ),
    );
    await pump(tester);
    expect(within(PedalButton.track1, 'Funk Wah'), findsOneWidget);
    expect(within(PedalButton.track2, 'Drive'), findsOneWidget);
    expect(within(PedalButton.track3, 'FX A3'), findsOneWidget);
    // Clear has no slot of its own: the target's label.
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
        pedalSetup: pedals({
          PedalButton.track2: [slot],
        }),
      ),
    );
    await pump(tester);
    expect(within(PedalButton.track2, 'Distortion'), findsOneWidget);
    expect(within(PedalButton.track2, 'Overdrive'), findsNothing);
  });
}
