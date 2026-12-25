import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_backing.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_backing_view.dart';
import 'package:segno/looper/view/foot_stage.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

/// The Backing face as it is drawn (SEG-60).
void main() {
  late _Control control;

  setUpAll(() => registerFallbackValue(Object()));

  setUp(() => control = _Control());

  const files = BackingState(
    prepared: [
      BackingItem(digest: 'a', name: 'Groove'),
      BackingItem(digest: 'b', name: 'Blues'),
      BackingItem(digest: 'c', name: 'Old take'),
      BackingItem(digest: 'd', name: 'Waltz'),
      BackingItem(digest: 'e', name: 'Encore'),
    ],
    loaded: BackingItem(digest: 'a', name: 'Groove'),
    selected: 'a',
    missing: {'c'},
    lengths: {'b': Duration(minutes: 4, seconds: 5)},
    player: BackingPlayerState(
      loaded: 'a',
      transport: BackingTransport.playing,
      position: 72 * 48000,
      frames: 220 * 48000,
      sampleRate: 48000,
    ),
  );

  Future<void> pump(
    WidgetTester tester,
    BackingState backing, {
    int page = 0,
  }) async {
    final looper = _Looper();
    final tracks = _Tracks();
    whenListen(
      control,
      const Stream<ControlState>.empty(),
      initialState: ControlState(
        mode: InteractionMode.backing,
        footBackingPage: page,
      ),
    );
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: const LooperState(tracks: [Track()]),
    );
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: []),
    );
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpApp(
      RepositoryProvider(
        create: (_) => LooperRepository(
          engine: FakeAudioEngine(),
          ticker: const Stream.empty(),
        ),
        child: MultiBlocProvider(
          providers: [
            BlocProvider<ControlCubit>.value(value: control),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<TracksCubit>.value(value: tracks),
            BlocProvider<BackingCubit>.value(
              value: stageBacking(BackingCubitState(backing: backing)),
            ),
            BlocProvider<BackingMixCubit>.value(value: stageBackingMix()),
          ],
          child: const Scaffold(body: FootBackingView()),
        ),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));
  Finder inPedal(PedalButton button, String text) =>
      find.descendant(of: pedal(button), matching: find.text(text));

  testWidgets('a pedal has a light exactly while its card can be pressed', (
    tester,
  ) async {
    for (final backing in [files, const BackingState()]) {
      await pump(tester, backing);
      final cards = {
        for (final card in tester.widgetList<FootPedalTarget>(
          find.byType(FootPedalTarget),
        ))
          if (card.pedal.enabled) card.pedal.button,
      };
      expect(
        usablePedals(
          const LooperState(),
          control.state,
          backing: FootBackingProjection(backing),
        ),
        cards,
      );
    }
  });

  testWidgets('Rec/Play says what it does: Pause, Play selected, Play', (
    tester,
  ) async {
    await pump(tester, files);
    expect(inPedal(PedalButton.recPlay, 'Pause'), findsOneWidget);
    await pump(tester, files.copyWith(selected: 'b'));
    expect(inPedal(PedalButton.recPlay, 'Play selected'), findsOneWidget);
    await pump(
      tester,
      files.copyWith(
        player: files.player.copyWith(transport: BackingTransport.paused),
      ),
    );
    expect(inPedal(PedalButton.recPlay, 'Play'), findsOneWidget);
  });

  testWidgets('shows the file in the player, its time and its end', (
    tester,
  ) async {
    await pump(tester, files.copyWith(selected: 'b'));
    expect(find.text('1:12 / 3:40'), findsOneWidget);
    expect(find.text('At the end: Stop'), findsOneWidget);
    expect(inPedal(PedalButton.track1, 'Playing'), findsOneWidget);
    expect(inPedal(PedalButton.track2, 'Selected · 4:05'), findsOneWidget);
    expect(inPedal(PedalButton.track3, 'Missing'), findsOneWidget);
  });

  testWidgets('a touch on a file is its pedal, and a missing one does '
      'nothing', (tester) async {
    await pump(tester, files);
    await tester.tap(pedal(PedalButton.track2));
    verify(() => control.footBackingPressed(PedalButton.track2, any()));
    verify(() => control.footBackingReleased(PedalButton.track2, any()));
    await tester.tap(pedal(PedalButton.track3));
    verifyNever(() => control.footBackingPressed(PedalButton.track3, any()));
  });

  testWidgets('the second page shows the rest and leaves empty places', (
    tester,
  ) async {
    await pump(tester, files, page: 1);
    expect(find.text('Files · page 2 of 2'), findsOneWidget);
    expect(inPedal(PedalButton.track1, 'Encore'), findsOneWidget);
    expect(pedal(PedalButton.track2), findsNothing);
  });

  testWidgets('with no files it says where they come from', (tester) async {
    await pump(tester, const BackingState());
    expect(find.text('No backing files in this session.'), findsOneWidget);
    expect(find.text('Add files from Library › Audio.'), findsOneWidget);
    expect(pedal(PedalButton.recPlay), findsNothing);
    expect(pedal(PedalButton.mode), findsOneWidget);
  });
}
