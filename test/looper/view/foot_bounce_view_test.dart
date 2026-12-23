import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_bounce.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/foot_bounce_view.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Tracks extends MockCubit<TracksState> implements TracksCubit;

void main() {
  late _Control control;

  setUpAll(() => registerFallbackValue(Object()));

  setUp(() => control = _Control());

  Future<void> pump(
    WidgetTester tester,
    FootBounceSelection selection, {
    int transpose = 0,
  }) async {
    final looper = _Looper();
    final tracks = _Tracks();
    whenListen(
      control,
      const Stream<ControlState>.empty(),
      initialState: ControlState(
        mode: InteractionMode.bounce,
        footBounce: selection,
      ),
    );
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: LooperState(
        transport: const TransportState(
          tempoBpm: 120,
          tempoSource: TempoSource.manual,
        ),
        tracks: [
          Track(
            state: TrackState.playing,
            lengthFrames: 96000,
            transpose: (stored: transpose, effective: transpose),
          ),
          const Track(channel: 1),
        ],
      ),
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
      MultiBlocProvider(
        providers: [
          BlocProvider<ControlCubit>.value(value: control),
          BlocProvider<LooperBloc>.value(value: looper),
          BlocProvider<TracksCubit>.value(value: tracks),
        ],
        child: const Scaffold(body: FootBounceView()),
      ),
    );
  }

  const plan = SelectedRenderPlan(
    frames: 96000,
    seconds: 2,
    commonCycle: true,
    beats: 4,
    bars: 1,
    pluginTracks: {0},
  );
  const chosen = SelectedRender(sources: {0});
  const undo = BounceStep(destination: 1, sources: {}, ready: true);

  testWidgets('the length buttons set whole bars or the common cycle', (
    tester,
  ) async {
    await pump(
      tester,
      const FootBounceSelection(
        render: chosen,
        verdict: EngineResult.ok,
        plan: plan,
      ),
    );
    expect(find.text('1 bar'), findsOneWidget);
    await tester.tap(find.byKey(const Key('foot_bounce_longer')));
    await tester.tap(find.byKey(const Key('foot_bounce_shorter')));
    await tester.tap(find.byKey(const Key('foot_bounce_common')));
    verifyInOrder([
      () => control.setFootBounceLength(2),
      () => control.setFootBounceLength(null),
    ]);
    verifyNever(() => control.setFootBounceLength(0));
  });

  testWidgets('says what the result leaves out', (tester) async {
    await pump(
      tester,
      const FootBounceSelection(
        render: chosen,
        verdict: EngineResult.ok,
        plan: plan,
      ),
      transpose: 3,
    );
    expect(find.textContaining('Plug-ins not included'), findsOneWidget);
    expect(find.textContaining('Transpose not included'), findsOneWidget);
  });

  testWidgets('warns before it replaces audio', (tester) async {
    await pump(
      tester,
      const FootBounceSelection(
        step: FootBounceStep.destination,
        render: chosen,
        destination: 0,
        verdict: EngineResult.ok,
        plan: plan,
      ),
    );
    expect(find.text('Replaces existing audio'), findsOneWidget);
    expect(find.text('Replace & bounce'), findsOneWidget);
  });

  testWidgets('a pedal contact and Exit reach Control', (tester) async {
    await pump(
      tester,
      const FootBounceSelection(
        step: FootBounceStep.done,
        route: FootBounceRoute(
          render: chosen,
          destination: 1,
          keepSources: true,
          plan: plan,
        ),
        undo: undo,
      ),
    );
    expect(find.text('Whole bounce'), findsOneWidget);
    await tester.tap(
      find.byKey(const Key('foot_bounce_pedal_undo')),
      warnIfMissed: false,
    );
    verify(() => control.footBouncePressed(PedalButton.undo, any()));
    verify(() => control.footBounceReleased(PedalButton.undo, any()));
    await tester.tap(find.byKey(const Key('foot_bounce_exit')));
    verify(() => control.setMode(InteractionMode.record));
  });

  testWidgets('every notice has its words', (tester) async {
    await pump(tester, const FootBounceSelection());
    final l10n = tester.element(find.byType(FootBounceView)).l10n;
    final words = {
      for (final notice in FootBounceNotice.values)
        if (notice != FootBounceNotice.landed)
          footBounceNoticeText(l10n, notice),
    };
    expect(words, hasLength(FootBounceNotice.values.length - 1));
  });
}
