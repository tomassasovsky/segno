import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_reverse_view.dart';
import 'package:segno/looper/view/take_bar_segments.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Repository extends Mock implements LooperRepository;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

void main() {
  late _Control control;
  late _Looper looper;
  late _Tracks tracks;
  late Map<PedalButton, Object> contacts;

  setUpAll(() => registerFallbackValue(Object()));

  setUp(() {
    control = _Control();
    looper = _Looper();
    tracks = _Tracks();
    contacts = {};
    for (final button in PedalButton.values) {
      when(() => control.footReversePressed(button, any())).thenAnswer((call) {
        contacts[button] = call.positionalArguments[1] as Object;
      });
    }
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: const LooperState(
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 48000),
          Track(
            channel: 1,
            state: TrackState.playing,
            lengthFrames: 48000,
            reversed: true,
          ),
          Track(channel: 2, state: TrackState.recording),
          Track(channel: 3),
          Track(
            channel: 4,
            state: TrackState.stopped,
            lengthFrames: 48000,
            reversed: true,
          ),
        ],
      ),
    );
    whenListen(
      tracks,
      const Stream<TracksState>.empty(),
      initialState: const TracksState(names: []),
    );
  });

  void given(ControlState state) => whenListen(
    control,
    const Stream<ControlState>.empty(),
    initialState: state,
  );

  Future<void> pump(WidgetTester tester, {LooperRepository? repository}) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpApp(
      RepositoryProvider<LooperRepository>.value(
        value: repository ?? liveLooperRepository(),
        child: MultiBlocProvider(
          providers: [
            BlocProvider<ControlCubit>.value(value: control),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<TracksCubit>.value(value: tracks),
          ],
          child: const Scaffold(body: FootReverseView()),
        ),
      ),
    );
  }

  Finder pedal(PedalButton button) =>
      find.byKey(Key('foot_pedal_${button.name}'));

  testWidgets('each column reads its direction', (tester) async {
    given(const ControlState(mode: InteractionMode.reverse, cursor: 1));
    await pump(tester);
    expect(find.text('Forward'), findsNWidgets(2));
    expect(find.text('Reverse'), findsOneWidget);
    expect(find.text('Turns around where it is in the loop.'), findsOneWidget);
    expect(
      find.text(
        'Playing backwards. Overdubbing waits until it plays forward again.',
      ),
      findsOneWidget,
    );
    expect(
      find.text('Recording now. Reverse works once the take ends.'),
      findsOneWidget,
    );
    expect(find.text('Empty'), findsWidgets);
    // A quiet mode: no cards and no strip.
    expect(find.text('Exit'), findsNothing);
  });

  testWidgets('a column counts its take while it records', (tester) async {
    final repository = _Repository();
    when(() => repository.playheads)
        .thenAnswer((_) => const Stream<Playhead>.empty());
    // 120 BPM at 1 kHz: a 2000-frame bar, so the take is in its fifth.
    when(() => repository.playhead)
        .thenReturn(const Playhead(captures: [TakeCapture(frames: 9000)]));
    when(() => repository.meters).thenReturn(const MeterLevels());
    when(() => repository.meterLevels)
        .thenAnswer((_) => const Stream<MeterLevels>.empty());
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: const LooperState(
        status: EngineStatus(sampleRate: 1000),
        transport: TransportState(
          tempoBpm: 120,
          tempoSource: TempoSource.manual,
        ),
        tracks: [Track(state: TrackState.recording, lengthFrames: 9000)],
      ),
    );
    given(const ControlState(mode: InteractionMode.reverse));
    await pump(tester, repository: repository);
    expect(find.text('5 bars · 1 layer'), findsOneWidget);
    final blocks = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((paint) => paint.painter)
        .whereType<TakeBlocksPainter>()
        .single;
    expect(blocks.blocksIn(400), hasLength(5));
  });

  testWidgets('a busy or empty track admits no contact', (tester) async {
    given(const ControlState(mode: InteractionMode.reverse));
    await pump(tester);
    await tester.tap(pedal(PedalButton.track3));
    await tester.tap(pedal(PedalButton.track4));
    verifyNever(() => control.footReversePressed(PedalButton.track3, any()));
    verifyNever(() => control.footReversePressed(PedalButton.track4, any()));
  });

  testWidgets('columns follow the shared bank', (tester) async {
    given(const ControlState(mode: InteractionMode.reverse, activeBank: 1));
    await pump(tester);
    expect(find.text('TRACK 5'), findsOneWidget);
    expect(find.text('Reverse'), findsOneWidget);
  });

  testWidgets('a contact is admitted, then completed by its own token', (
    tester,
  ) async {
    given(const ControlState(mode: InteractionMode.reverse));
    await pump(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(pedal(PedalButton.track2)),
    );
    verify(() => control.footReversePressed(PedalButton.track2, any()))
        .called(1);
    await gesture.up();
    verify(
      () => control.footReverseReleased(
        PedalButton.track2,
        contacts[PedalButton.track2]!,
      ),
    ).called(1);
  });
}
