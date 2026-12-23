import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_transpose.dart';
import 'package:segno/control/view/pedal_setup/pedal_hardware_face.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_transpose_view.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

Track _track(
  int channel, {
  int stored = 0,
  int? effective,
  bool refused = false,
}) => Track(
  channel: channel,
  state: TrackState.playing,
  lengthFrames: 48000,
  transpose: (stored: stored, effective: effective ?? stored),
  transposeRefused: refused,
);

void main() {
  late _Control control;
  late _Looper looper;
  late _Tracks tracks;

  setUpAll(() => registerFallbackValue(Object()));

  setUp(() {
    control = _Control();
    looper = _Looper();
    tracks = _Tracks();
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: []),
    );
  });

  Future<void> pump(
    WidgetTester tester,
    LooperState state, {
    Set<int> selected = const {},
    int bank = 0,
  }) async {
    whenListen(
      control,
      const Stream<ControlState>.empty(),
      initialState: ControlState(
        mode: InteractionMode.transpose,
        activeBank: bank,
        footTranspose: FootTransposeSelection(channels: selected),
      ),
    );
    whenListen(looper, const Stream<LooperState>.empty(), initialState: state);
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
        child: const Scaffold(body: FootTransposeView()),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_transpose_pedal_${button.name}'));

  SemanticsProperties semantics(PedalButton button) => find
      .ancestor(of: pedal(button), matching: find.byType(Semantics))
      .evaluate()
      .map((element) => (element.widget as Semantics).properties)
      .firstWhere((properties) => properties.button ?? false);

  Finder target(int channel, String text) => find.descendant(
    of: find.byKey(Key('foot_transpose_target_$channel')),
    matching: find.text(text),
  );

  testWidgets('lists the selection of both banks and lights it (screen 02)', (
    tester,
  ) async {
    await pump(
      tester,
      LooperState(
        tracks: [
          _track(0, stored: 2),
          _track(1, stored: -3),
          _track(2),
          const Track(channel: 3),
          _track(4, stored: 7),
        ],
      ),
      selected: {0, 1, 4},
      bank: 1,
    );
    expect(find.byType(PedalHardwareFace), findsNWidgets(10));
    expect(find.text('Transpose enabled · All tracks'), findsOneWidget);
    expect(target(0, '+2'), findsOneWidget);
    expect(target(1, '−3'), findsOneWidget);
    expect(target(4, '+7'), findsOneWidget);
    expect(semantics(PedalButton.track1).selected, isTrue);
    expect(semantics(PedalButton.track1).value, '+7 st');
    expect(semantics(PedalButton.track2).enabled, isFalse);
    expect(semantics(PedalButton.track2).hint, 'Empty');
    expect(semantics(PedalButton.bank).label, 'Bank B');
    expect(semantics(PedalButton.bank).selected, isTrue);
    expect(semantics(PedalButton.recPlay).selected, isTrue);
    expect(semantics(PedalButton.recPlay).hint, 'Hold · Bypass');
    expect(semantics(PedalButton.clear).hint, 'Hold · Reset');
  });

  testWidgets('with no selection Undo and Clear take no contact (screen 03)', (
    tester,
  ) async {
    await pump(tester, LooperState(tracks: [_track(0, stored: 2)]));
    expect(find.byKey(const Key('foot_transpose_prompt')), findsOneWidget);
    for (final button in [PedalButton.undo, PedalButton.clear]) {
      expect(semantics(button).enabled, isFalse);
      expect(semantics(button).hint, 'Select tracks');
      await tester.tap(pedal(button), warnIfMissed: false);
      verifyNever(() => control.footTransposePressed(button, any()));
    }
  });

  testWidgets('the pedal in the direction of the limit says so (screen 04)', (
    tester,
  ) async {
    await pump(
      tester,
      LooperState(tracks: [_track(0, stored: 12), _track(1, stored: -3)]),
      selected: {0, 1},
    );
    expect(semantics(PedalButton.clear).hint, 'Limit · Hold reset');
    expect(semantics(PedalButton.undo).hint, 'Hold · Reset');
  });

  testWidgets('while bypassed the pitches read Stored', (tester) async {
    await pump(
      tester,
      LooperState(
        transposeBypass: true,
        tracks: [_track(0, stored: 2, effective: 0)],
      ),
      selected: {0},
    );
    expect(find.text('Transpose bypassed · All tracks'), findsOneWidget);
    expect(target(0, 'TRACK 1 · Stored'), findsOneWidget);
    expect(semantics(PedalButton.recPlay).selected, isFalse);
    expect(semantics(PedalButton.recPlay).hint, 'Hold · Enable');
  });

  testWidgets('a pitch on its way reads apart from one given up on', (
    tester,
  ) async {
    await pump(
      tester,
      LooperState(
        tracks: [
          _track(0, stored: 2, effective: 0),
          _track(1, stored: 3, effective: 0, refused: true),
        ],
      ),
      selected: {0, 1},
    );
    expect(target(0, 'TRACK 1 · Rendering'), findsOneWidget);
    expect(target(1, 'TRACK 2 · Unavailable'), findsOneWidget);
  });

  testWidgets('Record / Play offers no Hold while it starts a take', (
    tester,
  ) async {
    await pump(tester, const LooperState(tracks: [Track()]));
    expect(semantics(PedalButton.recPlay).hint, isNot(contains('Hold')));
  });

  testWidgets('a semitone pedal admits its contact', (tester) async {
    await pump(tester, LooperState(tracks: [_track(0)]), selected: {0});
    final gesture = await tester.startGesture(
      tester.getCenter(pedal(PedalButton.clear)),
    );
    await tester.pump();
    verify(() => control.footTransposePressed(PedalButton.clear, any()))
        .called(1);
    await gesture.up();
    await tester.pump();
    verify(() => control.footTransposeReleased(PedalButton.clear, any()))
        .called(1);
  });
}
