import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart'
    hide EngineResult, TrackState;
import 'package:segno/library/cubit/save_audio_cubit.dart';

class _MockLooper extends Mock implements LooperRepository;

class _MockPerformance extends Mock implements PerformanceRepository;

class _MockJob extends Mock implements RenderJob;

Track _track(
  int channel, {
  TrackState state = TrackState.playing,
  int frames = 96000,
}) => Track(channel: channel, state: state, lengthFrames: frames);

const _tempo = TransportState(tempoBpm: 120, tempoSource: TempoSource.manual);

SelectedRenderPlan _plan({double? bars = 4}) => SelectedRenderPlan(
  frames: 384000,
  seconds: 8,
  commonCycle: true,
  bars: bars,
  beats: bars == null ? null : bars * 4,
);

void main() {
  late _MockLooper looper;
  late _MockPerformance performance;
  late _MockJob job;
  late GuardRegistry guards;
  late StreamController<LooperState> rigs;
  late StreamController<RenderProgress> progress;
  late Completer<RenderOutcome> outcome;
  late LooperState rig;
  late List<SelectedRender> measured;
  late SelectedRenderMeasurement Function(SelectedRender render) measure;

  setUpAll(() => registerFallbackValue(const SelectedRender(sources: {})));

  setUp(() {
    looper = _MockLooper();
    performance = _MockPerformance();
    job = _MockJob();
    guards = GuardRegistry();
    rigs = StreamController<LooperState>.broadcast(sync: true);
    progress = StreamController<RenderProgress>.broadcast(sync: true);
    outcome = Completer<RenderOutcome>();
    rig = LooperState(
      transport: _tempo,
      status: const EngineStatus(sampleRate: 48000),
      tracks: [
        _track(0),
        _track(1),
        const Track(channel: 2),
        _track(3, state: TrackState.overdubbing),
      ],
    );
    measured = [];
    measure = (_) => (result: EngineResult.ok, plan: _plan());
    when(() => looper.state).thenAnswer((_) => rig);
    when(() => looper.looperState).thenAnswer((_) => rigs.stream);
    when(() => looper.measureRender(any(), maxFrames: any(named: 'maxFrames')))
        .thenAnswer((call) {
          final render = call.positionalArguments.single as SelectedRender;
          measured.add(render);
          return measure(render);
        });
    when(() => looper.renderToFile(any(), any()))
        .thenAnswer((_) => (result: EngineResult.ok, job: job));
    when(() => job.progress).thenAnswer((_) => progress.stream);
    when(() => job.outcome).thenAnswer((_) => outcome.future);
    when(() => job.cancel()).thenAnswer((_) {
      if (outcome.isCompleted) return;
      outcome.complete(
        const RenderOutcome(result: EngineResult.ok, cancelled: true),
      );
    });
    when(
      () => performance.prepareSavedAudio(any(), frames: any(named: 'frames')),
    ).thenAnswer(
      (call) async => '/audio/${call.positionalArguments.single}.wav',
    );
    when(() => performance.deleteSavedAudio(any())).thenAnswer((_) async {});
  });

  tearDown(() async {
    await rigs.close();
    await progress.close();
  });

  SaveAudioCubit build({
    String name = 'Evening loop',
    List<String> taken = const [],
  }) {
    final cubit = SaveAudioCubit(
      looper: looper,
      performance: performance,
      guards: guards,
      name: name,
      taken: taken,
    );
    addTearDown(cubit.close);
    return cubit;
  }

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('starts with every recorded track, the common cycle, wrapped tails '
      'and no All tracks effects', () {
    final state = build().state;

    expect(state.chosen, {0, 1, 3});
    expect(state.available, {0, 1});
    expect(state.render, const SelectedRender(sources: {0, 1}));
    expect(state.plan, _plan());
    expect(state.ready, isTrue);
    expect(state.name, 'Evening loop');
  });

  test('a track that ends its overdub is saved too, and an empty one cannot '
      'be chosen', () {
    final cubit = build()..toggleTrack(2);
    expect(cubit.state.chosen, {0, 1, 3});

    rig = LooperState(
      transport: _tempo,
      status: rig.status,
      tracks: [_track(0), _track(1), const Track(channel: 2), _track(3)],
    );
    rigs.add(rig);

    expect(cubit.state.render.sources, {0, 1, 3});
  });

  test('Select all chooses every track, then none; with none nothing is '
      'measured or saved', () async {
    final cubit = build()..toggleTrack(0);
    expect(cubit.state.render.sources, {1});
    cubit.toggleAll();
    expect(cubit.state.render.sources, {0, 1});
    cubit.toggleAll();
    expect(cubit.state.render.sources, isEmpty);
    expect(cubit.state.ready, isFalse);

    measured.clear();
    await cubit.save(purpose: 'saving');
    expect(measured, isEmpty);
    verifyNever(() => looper.renderToFile(any(), any()));
  });

  test('the length steps in whole bars from the common cycle', () {
    measure = (render) => (
      result: EngineResult.ok,
      plan: _plan(bars: render.lengthBars?.toDouble() ?? 3.5),
    );
    final cubit = build();
    expect((cubit.state.shorter, cubit.state.longer), (3, 4));
    cubit.chooseLength(1);
    expect((cubit.state.shorter, cubit.state.longer), (null, 2));
    cubit.useCommonCycle();
    expect(cubit.state.render.lengthBars, isNull);
  });

  test('without a tempo there are no bars to choose', () {
    rig = LooperState(tracks: [_track(0)]);
    measure = (_) => (result: EngineResult.ok, plan: _plan(bars: null));
    final state = build().state;
    expect((state.shorter, state.longer), (null, null));
  });

  test('no common cycle says so, and the first length covers the longest '
      'track', () {
    measure = (render) => render.sources.length > 1 && render.lengthBars == null
        ? (result: EngineResult.noCommonCycle, plan: null)
        : (
            result: EngineResult.ok,
            plan: _plan(bars: render.sources.contains(1) ? 6.5 : 4),
          );
    final cubit = build();
    expect(cubit.state.shownProblem, SaveAudioProblem.noCommonCycle);
    expect(cubit.state.ready, isFalse);
    expect(cubit.state.longer, 7);
    cubit.chooseLength(7);
    expect(cubit.state.ready, isTrue);
  });

  test('a file longer than a WAV can hold is refused, and only shorter '
      'helps', () {
    measure = (_) => (result: EngineResult.capacity, plan: null);
    final cubit = build()..chooseLength(9);
    expect(cubit.state.shownProblem, SaveAudioProblem.tooLong);
    expect((cubit.state.shorter, cubit.state.longer), (8, null));
    verify(
      () => looper.measureRender(any(), maxFrames: SaveAudioCubit.maxFrames),
    ).called(greaterThan(0));
  });

  test('a name in use gets a number, and names are made safe', () {
    final cubit = build(taken: ['Evening Loop', 'evening loop 2']);
    expect(cubit.state.name, 'Evening loop 3');
    expect(cubit.state.isTaken(' EVENING LOOP '), isTrue);
    cubit.rename('../a:b');
    expect(cubit.state.name, '-a-b');
  });

  test('Save writes the choices, shows the progress and names the '
      'file', () async {
    final cubit = build()
      ..toggleTrack(1)
      ..includeMixFx(on: true)
      ..chooseTails(RenderTailRule.cut)
      ..chooseLength(8);
    final done = cubit.save(purpose: 'Saving Evening loop');
    await settle();
    expect(cubit.state.percent, 0);
    expect(guards.active.single.scope.item, '/audio/Evening loop.wav');

    progress.add(
      const RenderProgress(phase: RenderPhase.rendering, permille: 374),
    );
    expect(cubit.state.percent, 37);
    // Choices wait, and a second save does not start.
    cubit.toggleAll();
    await cubit.save(purpose: 'again');
    expect(cubit.state.render.sources, {0});

    outcome.complete(const RenderOutcome(result: EngineResult.ok));
    await done;
    expect(cubit.state.savedPath, '/audio/Evening loop.wav');
    expect(cubit.state.saving, isFalse);
    expect(guards.active, isEmpty);
    verify(
      () => looper.renderToFile(
        const SelectedRender(
          sources: {0},
          lengthBars: 8,
          tails: RenderTailRule.cut,
          mixFx: true,
        ),
        '/audio/Evening loop.wav',
      ),
    ).called(1);
    verify(() => performance.prepareSavedAudio('Evening loop', frames: 384000))
        .called(1);
    verifyNever(() => performance.deleteSavedAudio(any()));
  });

  test('a track that starts recording does not cancel the save', () async {
    final cubit = build();
    final done = cubit.save(purpose: 'saving');
    await settle();
    rigs.add(
      LooperState(
        transport: _tempo,
        status: rig.status,
        tracks: [
          _track(0, state: TrackState.overdubbing),
          _track(1),
        ],
      ),
    );
    expect(cubit.state.saving, isTrue);
    verifyNever(() => job.cancel());
    outcome.complete(const RenderOutcome(result: EngineResult.ok));
    await done;
    expect(cubit.state.savedPath, isNotNull);
  });

  test('Cancel stops the save, keeps the choices and leaves no file', () async {
    final cubit = build();
    final done = cubit.save(purpose: 'saving');
    await settle();
    cubit.cancel();
    await done;

    verify(() => job.cancel()).called(1);
    verify(() => performance.deleteSavedAudio('/audio/Evening loop.wav'))
        .called(1);
    expect(cubit.state.savedPath, isNull);
    expect(cubit.state.problem, isNull);
    expect(cubit.state.ready, isTrue);
  });

  test('closing cancels the save, even before it starts writing', () async {
    final first = build();
    final running = first.save(purpose: 'saving');
    await settle();
    await first.close();
    await running;
    verify(() => job.cancel()).called(1);

    final prepared = Completer<String>();
    when(
      () => performance.prepareSavedAudio(any(), frames: any(named: 'frames')),
    ).thenAnswer((_) => prepared.future);
    clearInteractions(looper);
    final second = build();
    final waiting = second.save(purpose: 'saving');
    await second.close();
    prepared.complete('/audio/x.wav');
    await waiting;
    verifyNever(() => looper.renderToFile(any(), any()));
  });

  for (final (result, problem) in [
    (EngineResult.tracksChanged, SaveAudioProblem.tracksChanged),
    (EngineResult.capacity, SaveAudioProblem.tooLong),
    (EngineResult.device, SaveAudioProblem.failed),
  ]) {
    test('a save that ends with $result says $problem until the next '
        'choice', () async {
      final cubit = build();
      outcome.complete(RenderOutcome(result: result));
      await cubit.save(purpose: 'saving');
      expect(cubit.state.shownProblem, problem);
      expect(cubit.state.savedPath, isNull);
      cubit.toggleTrack(0);
      expect(cubit.state.shownProblem, isNull);
    });
  }

  test('a save that fails as the file is finished leaves no file', () async {
    final cubit = build();
    final done = cubit.save(purpose: 'saving');
    await settle();
    outcome.complete(const RenderOutcome(result: EngineResult.device));
    await done;

    verify(() => performance.deleteSavedAudio('/audio/Evening loop.wav'))
        .called(1);
    expect(cubit.state.problem, isNotNull);
  });

  testWidgets('tracks held by something else can be saved once they are let '
      'go, though nothing on them moved', (tester) async {
    measure = (_) => (result: EngineResult.notReady, plan: null);
    final cubit = build();
    expect(cubit.state.ready, isFalse);
    await tester.pump(const Duration(seconds: 2));
    expect(cubit.state.ready, isFalse);

    measure = (_) => (result: EngineResult.ok, plan: _plan());
    await tester.pump(const Duration(seconds: 1));
    expect(cubit.state.ready, isTrue);
    final count = measured.length;
    await tester.pump(const Duration(seconds: 2));
    expect(measured, hasLength(count));
  });

  test('a save the engine does not start says why', () async {
    when(() => looper.renderToFile(any(), any()))
        .thenReturn((result: EngineResult.alreadyRunning, job: null));
    final cubit = build();
    await cubit.save(purpose: 'saving');
    expect(cubit.state.problem, SaveAudioProblem.busy);
    expect(guards.active, isEmpty);
  });

  test('no space, a name just taken and a shutdown each stop it before '
      'anything is written', () async {
    final cubit = build();
    void refuse(Object error) => when(
      () => performance.prepareSavedAudio(any(), frames: any(named: 'frames')),
    ).thenThrow(error);

    refuse(const SavedAudioNoSpace());
    await cubit.save(purpose: 'saving');
    expect(cubit.state.problem, SaveAudioProblem.noSpace);

    refuse(const SavedAudioNameTaken('Evening loop'));
    await cubit.save(purpose: 'saving');
    expect(cubit.state.problem, SaveAudioProblem.nameTaken);
    expect(cubit.state.isTaken('Evening loop'), isTrue);

    when(
      () => performance.prepareSavedAudio(any(), frames: any(named: 'frames')),
    ).thenAnswer((_) async => '/audio/x.wav');
    guards.enter(
      GuardKind.restart,
      const GuardScope.internal(),
      purpose: 'power off',
    );
    await cubit.save(purpose: 'saving');
    expect(cubit.state.problem, SaveAudioProblem.busy);
    verifyNever(() => looper.renderToFile(any(), any()));
    verifyNever(() => performance.deleteSavedAudio(any()));
  });
}
