import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/looper/view/foot_tempo_view.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

class _Tempo extends MockCubit<TempoState> implements TempoCubit;

const _ready = TempoState(clickModeReady: true, recordStartReady: true);

const _manual = TransportState(
  tempoBpm: 120,
  tempoSource: TempoSource.manual,
  clickMode: ClickMode.playRec,
);

const _running = EngineStatus(isConnected: true, devicePresent: true);

void main() {
  late _Control control;

  setUpAll(() {
    registerFallbackValue(Object());
    registerFallbackValue(PedalButton.mode);
  });

  setUp(() => control = _Control());

  Future<void> pump(
    WidgetTester tester,
    LooperState state, {
    TempoState settings = _ready,
    bool still = true,
    Stream<LooperState> states = const Stream.empty(),
  }) async {
    final looper = _Looper();
    final tracks = _Tracks();
    final tempo = _Tempo();
    whenListen(looper, states, initialState: state);
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: []),
    );
    whenListen(tempo, const Stream<TempoState>.empty(), initialState: settings);
    whenListen(
      control,
      const Stream<ControlState>.empty(),
      initialState: const ControlState(mode: InteractionMode.tempo),
    );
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
            BlocProvider<TempoCubit>.value(value: tempo),
          ],
          child: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: still),
              child: const Scaffold(body: FootTempoView()),
            ),
          ),
        ),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));

  /// How strongly the card saying [text] in [button]'s pedal is drawn.
  double strength(WidgetTester tester, PedalButton button, String text) =>
      tester
          .widget<AnimatedOpacity>(
            find
                .ancestor(
                  of: find.descendant(
                    of: pedal(button),
                    matching: find.text(text),
                  ),
                  matching: find.byType(AnimatedOpacity),
                )
                .first,
          )
          .opacity;

  bool isOn(WidgetTester tester, PedalButton button) => tester
      .widget<FootSwitchedCard>(
        find.descendant(
          of: pedal(button),
          matching: find.byType(FootSwitchedCard),
        ),
      )
      .switched
      .on;

  testWidgets('says the tempo, the click and the count-in, and lights what '
      'is on', (tester) async {
    await pump(tester, const LooperState(status: _running, transport: _manual));
    expect(find.text('120'), findsOneWidget);
    expect(find.text('Always'), findsOneWidget);
    expect(find.text('Off'), findsOneWidget);
    expect(isOn(tester, PedalButton.track2), isTrue);
    expect(isOn(tester, PedalButton.track3), isFalse);
    for (final (button, text) in [
      (PedalButton.undo, '−1 BPM'),
      (PedalButton.clear, '+1 BPM'),
      (PedalButton.clear, 'Clear tempo'),
      (PedalButton.track1, 'Tap tempo'),
      (PedalButton.track2, 'Hear click'),
      (PedalButton.track3, 'Count-in'),
      (PedalButton.track4, 'Half the tempo'),
      (PedalButton.track4, 'Double the tempo'),
    ]) {
      expect(strength(tester, button, text), 1, reason: text);
    }
  });

  testWidgets('with no tempo, Clear, half and double are faint', (
    tester,
  ) async {
    await pump(tester, const LooperState(status: _running));
    expect(find.text('—'), findsOneWidget);
    expect(find.text('No tempo'), findsOneWidget);
    expect(strength(tester, PedalButton.clear, '+1 BPM'), 1);
    expect(strength(tester, PedalButton.clear, 'Clear tempo'), lessThan(1));
    expect(strength(tester, PedalButton.track4, 'Half the tempo'), lessThan(1));
    expect(
      strength(tester, PedalButton.track4, 'Double the tempo'),
      lessThan(1),
    );
    await tester.tap(pedal(PedalButton.track4));
    verifyNever(() => control.footTempoPressed(any(), any()));
  });

  testWidgets('loops that follow the tempo leave only Clear tempo faint', (
    tester,
  ) async {
    await pump(
      tester,
      const LooperState(
        status: _running,
        transport: _manual,
        tempoFollow: TempoFollowState.retimes,
      ),
    );
    expect(strength(tester, PedalButton.clear, 'Clear tempo'), lessThan(1));
    expect(strength(tester, PedalButton.undo, '−1 BPM'), 1);
    expect(strength(tester, PedalButton.track1, 'Tap tempo'), 1);
  });

  testWidgets('a locked tempo is faint, says so, and still takes a stomp', (
    tester,
  ) async {
    await pump(
      tester,
      const LooperState(
        status: _running,
        transport: _manual,
        tempoFollow: TempoFollowState.busy,
      ),
      settings: const TempoState(
        clickModeReady: true,
        clickModeCaptureLocked: true,
      ),
    );
    expect(find.text('Locked'), findsOneWidget);
    for (final (button, text) in [
      (PedalButton.undo, '−1 BPM'),
      (PedalButton.clear, '+1 BPM'),
      (PedalButton.clear, 'Clear tempo'),
      (PedalButton.track1, 'Tap tempo'),
      (PedalButton.track2, 'Hear click'),
      (PedalButton.track3, 'Count-in'),
      (PedalButton.track4, 'Half the tempo'),
    ]) {
      expect(strength(tester, button, text), lessThan(1), reason: text);
    }
    await tester.tap(pedal(PedalButton.track1));
    verify(() => control.footTempoPressed(PedalButton.track1, any())).called(1);
    verify(() => control.footTempoReleased(PedalButton.track1, any()))
        .called(1);
  });

  testWidgets('the Tap card flashes at the start of each beat', (tester) async {
    double flash() => tester
        .widget<FadeTransition>(find.byKey(const Key('beat_flash')))
        .opacity
        .value;
    await pump(
      tester,
      const LooperState(status: _running, transport: _manual),
      still: false,
    );
    expect(flash(), greaterThan(0.3));
    await tester.pump(const Duration(milliseconds: 300));
    expect(flash(), 0);
    // 120 BPM: the next beat is at 500 ms.
    await tester.pump(const Duration(milliseconds: 210));
    expect(flash(), greaterThan(0.3));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the flash leaves nothing behind on the beat it follows', (
    tester,
  ) async {
    final states = StreamController<LooperState>.broadcast();
    addTearDown(states.close);
    LooperState at(int beat) => LooperState(
      status: _running,
      transport: TransportState(
        tempoBpm: 120,
        tempoSource: TempoSource.manual,
        currentBeat: beat,
      ),
    );
    await pump(tester, at(0), still: false, states: states.stream);
    final kept = <Object>{};
    void track(ObjectEvent event) {
      if (event.object is! CurvedAnimation) return;
      if (event is ObjectCreated) kept.add(event.object);
      if (event is ObjectDisposed) kept.remove(event.object);
    }

    FlutterMemoryAllocations.instance.addListener(track);
    addTearDown(() => FlutterMemoryAllocations.instance.removeListener(track));
    for (var beat = 1; beat < 8; beat++) {
      states.add(at(beat % 4));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(kept, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('stopped, the tempo pedals are faint and say why; the click and '
      'the count-in still change', (tester) async {
    await pump(tester, const LooperState(transport: _manual));
    for (final (button, text) in [
      (PedalButton.undo, '−1 BPM'),
      (PedalButton.clear, '+1 BPM'),
      (PedalButton.clear, 'Clear tempo'),
      (PedalButton.track1, 'Tap tempo'),
      (PedalButton.track4, 'Half the tempo'),
      (PedalButton.track4, 'Double the tempo'),
    ]) {
      expect(strength(tester, button, text), lessThan(1), reason: text);
    }
    expect(strength(tester, PedalButton.track2, 'Hear click'), 1);
    expect(strength(tester, PedalButton.track3, 'Count-in'), 1);
    expect(find.text('Locked'), findsNothing);
    await tester.tap(pedal(PedalButton.track1));
    verify(() => control.footTempoPressed(PedalButton.track1, any())).called(1);
  });

  testWidgets('no flash with no tempo, nor with reduced motion', (
    tester,
  ) async {
    await pump(tester, const LooperState(status: _running), still: false);
    expect(find.byKey(const Key('beat_flash')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await pump(tester, const LooperState(status: _running, transport: _manual));
    expect(find.byKey(const Key('beat_flash')), findsNothing);
  });
}
