import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_hold_card.dart';
import 'package:segno/looper/view/foot_mute_view.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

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

  void given(ControlState state, LooperState loops) {
    whenListen(
      control,
      const Stream<ControlState>.empty(),
      initialState: state,
    );
    whenListen(looper, const Stream<LooperState>.empty(), initialState: loops);
  }

  const running = LooperState(
    tracks: [
      Track(state: TrackState.playing, lengthFrames: 48000),
      Track(
        channel: 1,
        state: TrackState.playing,
        lengthFrames: 48000,
        muted: true,
      ),
      Track(channel: 2),
      Track(channel: 3),
    ],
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
          ],
          child: const Scaffold(body: FootMuteView()),
        ),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));

  testWidgets('each recorded loop offers Mute or Unmute; Rec/Play and Mode '
      'follow the setup', (tester) async {
    given(const ControlState(mode: InteractionMode.mute), running);
    await pump(tester);
    expect(find.text('Mute TRACK 1'), findsOneWidget);
    expect(find.text('Unmute TRACK 2'), findsOneWidget);
    // Empty loops have no card.
    expect(find.byKey(const Key('foot_card_track3')), findsNothing);
    expect(find.text('Bring back all'), findsOneWidget);
    // Default setup: Mode returns to Tracks, its hold enters Custom, and a
    // Rec/Play hold undoes.
    expect(find.text('Tracks'), findsOneWidget);
    expect(find.text('Custom'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    // Stop, Undo, Clear and Bank work as in Tracks: no cells.
    expect(find.byKey(const Key('foot_cell_stop')), findsNothing);
    expect(find.byKey(const Key('foot_cell_bank')), findsNothing);
  });

  testWidgets('a stopped loop brings back the chosen ones', (tester) async {
    given(
      const ControlState(mode: InteractionMode.mute),
      const LooperState(
        tracks: [Track(state: TrackState.stopped, lengthFrames: 48000)],
      ),
    );
    await pump(tester);
    expect(find.text('Bring back chosen'), findsOneWidget);
  });

  testWidgets('a track hold that clears names the track', (tester) async {
    given(
      ControlState(
        mode: InteractionMode.mute,
        pedalSetup: const PedalSetup().copyWith(
          trackHold: TrackHold.clearTrack,
        ),
      ),
      running,
    );
    await pump(tester);
    expect(find.text('Clear TRACK 1'), findsOneWidget);
    expect(find.text('Clear TRACK 2'), findsOneWidget);
    // The clear fires after its pause and the hold time: the card's fill
    // waits that pause too, so it is full when the clear fires.
    final card = tester.widget<FootHoldCard>(
      find.ancestor(
        of: find.byKey(const Key('foot_hold_track1')),
        matching: find.byType(FootHoldCard),
      ),
    );
    expect(card.pause, ControlCubit.clearTrackPause);
  });

  testWidgets('a touch on a column is a press of its pedal', (tester) async {
    given(const ControlState(mode: InteractionMode.mute), running);
    await pump(tester);
    await tester.tap(pedal(PedalButton.track1));
    await tester.pump();
    verify(() => control.footMutePressed(PedalButton.track1, any())).called(1);
    verify(() => control.footMuteReleased(PedalButton.track1, any())).called(1);
  });
}
