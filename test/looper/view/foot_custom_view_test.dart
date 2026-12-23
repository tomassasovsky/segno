import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_custom_view.dart';
import 'package:segno/performance/performance.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Recorder extends MockCubit<PerformanceRecorderState>
    implements PerformanceRecorderCubit;

const _fade = TrackOperationAction(
  operation: TrackOperation.fade,
  scope: SelectedTrackScope(),
);

final PedalSetup _setup = const PedalSetup()
    .withCustom(
      PedalButton.track1,
      bank: 0,
      pair: const ControlGesturePair(
        press: SelectTrackAction(0),
        hold: CommandAction(ControlCommand.tapTempo),
      ),
    )
    .withCustom(
      PedalButton.track1,
      bank: 1,
      pair: const ControlGesturePair(press: _fade),
    )
    .withCustom(
      PedalButton.undo,
      bank: 0,
      pair: const ControlGesturePair(hold: CommandAction(ControlCommand.redo)),
    )
    .withCustom(
      PedalButton.clear,
      bank: 0,
      pair: const ControlGesturePair(
        press: UnavailableAction('future:thing'),
        hold: UnavailableAction('future:other'),
      ),
    )
    .withCustom(
      PedalButton.stop,
      bank: 0,
      pair: const ControlGesturePair(
        press: CommandAction(ControlCommand.recordPerformance),
      ),
    );

void main() {
  late _Control control;
  late _Tracks tracks;
  late _Looper looper;
  late _Recorder recorder;
  late Map<PedalButton, Object> contacts;

  setUpAll(() => registerFallbackValue(Object()));

  setUp(() {
    control = _Control();
    tracks = _Tracks();
    looper = _Looper();
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: const LooperState(),
    );
    recorder = _Recorder();
    contacts = {};
    for (final button in PedalButton.values) {
      when(() => control.footCustomPressed(button, any())).thenAnswer((call) {
        contacts[button] = call.positionalArguments[1] as Object;
      });
    }
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: ['Drums']),
    );
    whenListen(
      recorder,
      const Stream<PerformanceRecorderState>.empty(),
      initialState: const PerformanceRecorderIdle(),
    );
  });

  void given(ControlState state) => whenListen(
    control,
    const Stream<ControlState>.empty(),
    initialState: state,
  );

  ControlState custom({int bank = 0, Map<PedalButton, bool> lit = const {}}) =>
      ControlState(
        mode: InteractionMode.custom,
        pedalSetup: _setup,
        activeBank: bank,
        customLit: lit,
      );

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpApp(
      RepositoryProvider<LooperRepository>.value(
        value: liveLooperRepository(),
        child: MultiBlocProvider(
          providers: [
            BlocProvider<ControlCubit>.value(value: control),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<TracksCubit>.value(value: tracks),
            BlocProvider<PerformanceRecorderCubit>.value(value: recorder),
          ],
          child: const Scaffold(body: FootCustomView()),
        ),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));

  Finder within(PedalButton button, String text) => find.descendant(
    of: pedal(button),
    matching: find.textContaining(text, findRichText: true),
  );

  testWidgets('each pedal names its assignment; the strip shows all six', (
    tester,
  ) async {
    given(custom());
    await pump(tester);
    expect(within(PedalButton.track1, 'Select Drums'), findsOneWidget);
    expect(within(PedalButton.track1, 'Tap tempo'), findsOneWidget);
    // Hold only: the pedal's own name, with the Hold under it.
    expect(within(PedalButton.undo, 'Undo'), findsWidgets);
    expect(within(PedalButton.undo, 'Redo'), findsOneWidget);
    expect(within(PedalButton.clear, 'Unavailable'), findsWidgets);
    expect(find.textContaining('future:'), findsNothing);
    expect(within(PedalButton.stop, 'Record performance'), findsOneWidget);
    // Unassigned, Rec/Play does nothing: its cell is dimmed.
    expect(within(PedalButton.recPlay, '—'), findsOneWidget);
    expect(within(PedalButton.mode, 'Exit'), findsOneWidget);
    expect(within(PedalButton.bank, 'Bank B'), findsOneWidget);
    // Unassigned track pedals have no card.
    expect(find.byKey(const Key('foot_card_track2')), findsNothing);
  });

  testWidgets('Stop, Undo, Redo and Rec/Play name the selected track, and '
      'follow it (SEG-167)', (tester) async {
    final first = ControlState(
      mode: InteractionMode.custom,
      pedalSetup: PedalSetup.fresh,
    );
    final states = StreamController<ControlState>();
    addTearDown(states.close);
    whenListen(control, states.stream, initialState: first);
    await pump(tester);
    expect(within(PedalButton.recPlay, 'Rec/Play Drums'), findsOneWidget);
    expect(within(PedalButton.stop, 'Stop Drums'), findsOneWidget);
    expect(within(PedalButton.undo, 'Undo Drums'), findsOneWidget);
    expect(within(PedalButton.undo, 'Redo Drums'), findsOneWidget);
    // Clear all still names every track, not the selected one.
    expect(within(PedalButton.clear, 'Clear all'), findsOneWidget);
    expect(find.textContaining('Stop all'), findsNothing);
    states.add(first.copyWith(cursor: 1));
    await tester.pumpAndSettle();
    expect(within(PedalButton.stop, 'Stop TRACK 2'), findsOneWidget);
    expect(within(PedalButton.undo, 'Redo TRACK 2'), findsOneWidget);
    expect(within(PedalButton.stop, 'Stop Drums'), findsNothing);
  });

  testWidgets('Undo and Redo name no track while they would change others '
      '(SEG-167)', (tester) async {
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: const LooperState(
        tracks: [Track(clearRestore: true), Track(channel: 1)],
        undoableClear: UndoableClear.all,
        undoableClearTracks: {0, 1},
        redoableClearAll: {0, 1},
      ),
    );
    given(
      ControlState(mode: InteractionMode.custom, pedalSetup: PedalSetup.fresh),
    );
    await pump(tester);
    expect(within(PedalButton.undo, 'Undo Drums'), findsNothing);
    expect(within(PedalButton.undo, 'Redo Drums'), findsNothing);
    expect(within(PedalButton.undo, 'Redo'), findsOneWidget);
    expect(within(PedalButton.stop, 'Stop Drums'), findsOneWidget);
  });

  testWidgets('a long track name shrinks on the Hold card, and keeps its end', (
    tester,
  ) async {
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: ['LEAD GUITAR NUMBER 2']),
    );
    given(
      ControlState(mode: InteractionMode.custom, pedalSetup: PedalSetup.fresh),
    );
    await pump(tester);
    final redo = find.text('Redo LEAD GUITAR NUMBER 2', findRichText: true);
    expect(redo, findsOneWidget);
    expect(
      tester.renderObject<RenderParagraph>(redo).didExceedMaxLines,
      isFalse,
    );
  });

  testWidgets('Bank flips the bank-keyed cards', (tester) async {
    given(custom(bank: 1));
    await pump(tester);
    expect(within(PedalButton.bank, 'Bank A'), findsOneWidget);
    expect(
      within(PedalButton.track1, 'Selected track\u00a0· Fade'),
      findsOneWidget,
    );
    expect(find.text('TRACK 5'), findsOneWidget);
  });

  testWidgets('an unavailable action still takes the press', (tester) async {
    given(custom());
    await pump(tester);
    await tester.tap(pedal(PedalButton.clear));
    await tester.pump();
    verify(() => control.footCustomPressed(PedalButton.clear, any())).called(1);
  });

  testWidgets('only unassigned pedals admit no contact', (tester) async {
    given(custom());
    await pump(tester);
    for (final button in [
      PedalButton.track2,
      PedalButton.track3,
      PedalButton.track4,
    ]) {
      await tester.tap(pedal(button));
      verifyNever(() => control.footCustomPressed(button, any()));
    }
    for (final button in [PedalButton.track1, PedalButton.undo]) {
      await tester.tap(pedal(button));
      verify(() => control.footCustomPressed(button, any())).called(1);
    }
  });

  testWidgets('while a performance records, its pedal offers to stop it', (
    tester,
  ) async {
    whenListen(
      recorder,
      const Stream<PerformanceRecorderState>.empty(),
      initialState: const PerformanceRecorderArmed(
        elapsed: Duration(minutes: 1, seconds: 23),
        overrun: false,
      ),
    );
    given(custom(lit: const {PedalButton.stop: true}));
    await pump(tester);
    expect(within(PedalButton.stop, 'Stop capture'), findsOneWidget);
  });

  testWidgets('a contact is admitted, then completed by its own token; a '
      'semantic long press runs the Hold', (tester) async {
    given(custom());
    await pump(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(pedal(PedalButton.track1)),
    );
    await tester.pump();
    verify(() => control.footCustomPressed(PedalButton.track1, any()))
        .called(1);
    // Pressed at once: the content dims, with no ink.
    double opacity() => tester
        .widget<AnimatedOpacity>(
          find
              .descendant(
                of: pedal(PedalButton.track1),
                matching: find.byType(AnimatedOpacity),
              )
              .first,
        )
        .opacity;
    expect(opacity(), 0.4);
    expect(find.byType(InkWell), findsNothing);
    await gesture.up();
    await tester.pump();
    expect(opacity(), 1);
    verify(
      () => control.footCustomReleased(
        PedalButton.track1,
        contacts[PedalButton.track1]!,
      ),
    ).called(1);
    final semantics = tester.widget<Semantics>(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics && widget.properties.label == 'Select Drums',
      ),
    );
    semantics.properties.onLongPress!();
    verify(
      () => control.activateFootCustomPedal(PedalButton.track1, hold: true),
    ).called(1);
  });
}
