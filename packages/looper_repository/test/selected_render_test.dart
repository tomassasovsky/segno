import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/segno_engine.dart'
    show
        RenderJobState,
        RenderJobStatus,
        RenderMethod,
        RenderPlan,
        RenderRequest,
        RenderTails,
        RenderTarget;

import 'helpers/fake_audio_engine.dart';

void main() {
  group('Shared render recipe', () {
    late FakeAudioEngine engine;
    late LooperRepository repository;

    setUp(() {
      engine = FakeAudioEngine();
      engine.nextSnapshot = engine.nextSnapshot.copyWith(
        sampleRate: 48000,
        tsNum: 3,
      );
      repository = LooperRepository(
        engine: engine,
        ticker: const Stream.empty(),
        renderPollInterval: const Duration(milliseconds: 1),
      );
    });
    tearDown(() => repository.dispose());

    const render = SelectedRender(sources: {0, 2});

    test('measures through a memory request and reads the plan in bars', () {
      engine.measureRenderAnswer = (
        result: le.EngineResult.ok,
        plan: const RenderPlan(
          frames: 144000,
          method: RenderMethod.chosenLength,
          beatsMilli: 6000,
          tempoSet: true,
          pluginTracks: {2},
          fadedTracks: {0},
        ),
      );
      final measured = repository.measureRender(
        render.copyWith(lengthBars: 2, tails: RenderTailRule.cut, mixFx: true),
        maxFrames: 200000,
      );
      expect(measured.result, EngineResult.ok);
      expect(
        measured.plan,
        const SelectedRenderPlan(
          frames: 144000,
          seconds: 3,
          commonCycle: false,
          beats: 6,
          bars: 2,
          pluginTracks: {2},
          fadedTracks: {0},
        ),
      );
      expect(
        engine.renderRequests.single,
        const RenderRequest(
          sources: {0, 2},
          lengthBars: 2,
          tails: RenderTails.cut,
          mixFx: true,
          maxFrames: 200000,
        ),
      );
    });

    test('reads a plan without a tempo in seconds only', () {
      final measured = repository.measureRender(render);
      expect(measured.plan!.tempoSet, isFalse);
      expect(measured.plan!.bars, isNull);
      expect(measured.plan!.seconds, 48 / 48000);
      expect(measured.plan!.commonCycle, isTrue);
    });

    test('passes refusals through without a plan', () {
      engine.measureRenderAnswer = (
        result: le.EngineResult.noCommonCycle,
        plan: null,
      );
      final measured = repository.measureRender(render);
      expect(measured.result, EngineResult.noCommonCycle);
      expect(measured.plan, isNull);
    });

    test('is not ready while a Session owns the engine audio', () {
      repository.blockStartForSessionBoot();
      expect(repository.measureRender(render).result, EngineResult.notReady);
      final begun = repository.renderToFile(render, '/tmp/x.wav');
      expect(begun.result, EngineResult.notReady);
      expect(begun.job, isNull);
      expect(engine.renderRequests, isEmpty);
    });

    test('a file render reports progress, publishes, then releases', () async {
      engine.renderStatuses = const [
        RenderJobStatus(state: RenderJobState.freezing, permille: 0),
        RenderJobStatus(state: RenderJobState.rendering, permille: 400),
        RenderJobStatus(state: RenderJobState.done, permille: 1000),
      ];
      final begun = repository.renderToFile(render, '/tmp/mix.wav');
      expect(begun.result, EngineResult.ok);
      final job = begun.job!;
      final seen = <RenderProgress>[];
      job.progress.listen(seen.add);
      expect(
        await job.outcome,
        const RenderOutcome(result: EngineResult.ok, path: '/tmp/mix.wav'),
      );
      expect(seen.map((p) => p.permille), [0, 400, 1000]);
      expect(engine.renderRequests.single.target, RenderTarget.file);
      expect(engine.renderRequests.single.path, '/tmp/mix.wav');
      expect(engine.cancelledRenders, [1]); // released once published
    });

    test('a memory render keeps its result until released', () async {
      engine
        ..renderSamples = Float32List.fromList([1, 2, 3, 4])
        ..beginRenderAnswer = (result: le.EngineResult.ok, job: 7);
      final job = repository.renderToMemory(render, maxFrames: 1440000).job!;
      expect(await job.outcome, const RenderOutcome(result: EngineResult.ok));
      expect(engine.renderRequests.single.maxFrames, 1440000);
      expect(engine.cancelledRenders, isEmpty);
      expect(job.copySamples(maxFrames: 2), [1, 2, 3, 4]);
      job.release();
      expect(engine.cancelledRenders, [7]);
    });

    test('a failed render carries its reason', () async {
      engine.renderStatuses = const [
        RenderJobStatus(
          state: RenderJobState.failed,
          permille: 120,
          failure: le.EngineResult.tracksChanged,
        ),
      ];
      final job = repository.renderToFile(render, '/tmp/a.wav').job!;
      expect(
        await job.outcome,
        const RenderOutcome(result: EngineResult.tracksChanged),
      );
    });

    test('a job the engine no longer holds ends as invalid', () async {
      engine.renderStatuses = const [];
      final job = repository.renderToMemory(render, maxFrames: 10).job!;
      expect(
        await job.outcome,
        const RenderOutcome(result: EngineResult.invalid),
      );
    });

    test('cancel releases the job and ends it as cancelled', () async {
      engine.renderStatuses = const [
        RenderJobStatus(state: RenderJobState.rendering, permille: 10),
      ];
      final job = repository.renderToFile(render, '/tmp/b.wav').job!..cancel();
      expect(
        await job.outcome,
        const RenderOutcome(result: EngineResult.ok, cancelled: true),
      );
      expect(engine.cancelledRenders, [1]);
      job.cancel(); // once only
      expect(engine.cancelledRenders, [1]);
    });

    test('reads bars as four beats without a time signature', () {
      engine.nextSnapshot = engine.nextSnapshot.copyWith(tsNum: 0);
      engine.measureRenderAnswer = (
        result: le.EngineResult.ok,
        plan: const RenderPlan(
          frames: 192000,
          method: RenderMethod.chosenLength,
          beatsMilli: 8000,
          tempoSet: true,
        ),
      );
      final plan = repository.measureRender(render).plan!;
      expect(plan.beats, 8);
      expect(plan.bars, 2); // the engine's own 4/4 default
    });

    test('names Once tracks a chosen length cuts', () {
      engine.measureRenderAnswer = (
        result: le.EngineResult.ok,
        plan: const RenderPlan(
          frames: 38400,
          method: RenderMethod.chosenLength,
          beatsMilli: 4000,
          tempoSet: true,
          onceCutTracks: {2},
        ),
      );
      expect(repository.measureRender(render).plan!.onceCutTracks, {2});
    });

    test('progress moves while sources are staged', () async {
      engine.renderStatuses = const [
        RenderJobStatus(state: RenderJobState.freezing, permille: 0),
        RenderJobStatus(state: RenderJobState.staging, permille: 120),
        RenderJobStatus(state: RenderJobState.staging, permille: 300),
        RenderJobStatus(state: RenderJobState.rendering, permille: 600),
        RenderJobStatus(state: RenderJobState.done, permille: 1000),
      ];
      final job = repository.renderToFile(render, '/tmp/s.wav').job!;
      final seen = <RenderProgress>[];
      job.progress.listen(seen.add);
      await job.outcome;
      expect(seen, const [
        RenderProgress(phase: RenderPhase.freezing, permille: 0),
        RenderProgress(phase: RenderPhase.staging, permille: 120),
        RenderProgress(phase: RenderPhase.staging, permille: 300),
        RenderProgress(phase: RenderPhase.rendering, permille: 600),
        RenderProgress(phase: RenderPhase.done, permille: 1000),
      ]);
    });

    test('a job the callback never freezes ends as a device failure', () async {
      final timed = LooperRepository(
        engine: engine,
        ticker: const Stream.empty(),
        renderPollInterval: const Duration(milliseconds: 1),
        renderFreezeTimeout: const Duration(milliseconds: 20),
      );
      addTearDown(timed.dispose);
      engine.renderStatuses = const [
        RenderJobStatus(state: RenderJobState.freezing, permille: 0),
      ];
      final job = timed.renderToMemory(render, maxFrames: 10).job!;
      expect(
        await job.outcome,
        const RenderOutcome(result: EngineResult.device),
      );
      expect(engine.cancelledRenders, [1]);
      expect(job.holdsResult, isFalse);
    });

    test('a held memory result is never replaced by another render', () async {
      final job = repository.renderToMemory(render, maxFrames: 10).job!;
      await job.outcome;
      expect(job.holdsResult, isTrue);
      final refused = repository.renderToFile(render, '/tmp/d.wav');
      expect(refused.result, EngineResult.alreadyRunning);
      expect(refused.job, isNull);
      expect(engine.renderRequests, hasLength(1));
      job.release();
      expect(job.holdsResult, isFalse);
      expect(
        repository.renderToFile(render, '/tmp/d.wav').result,
        EngineResult.ok,
      );
    });

    test('begin refusals return no job', () {
      engine.beginRenderAnswer = (
        result: le.EngineResult.alreadyRunning,
        job: 0,
      );
      final begun = repository.renderToMemory(render, maxFrames: 10);
      expect(begun.result, EngineResult.alreadyRunning);
      expect(begun.job, isNull);
    });

    test('dispose cancels a running render', () async {
      engine.renderStatuses = const [
        RenderJobStatus(state: RenderJobState.rendering, permille: 10),
      ];
      final job = repository.renderToFile(render, '/tmp/c.wav').job!;
      await repository.dispose();
      expect(engine.cancelledRenders, [1]);
      expect((await job.outcome).cancelled, isTrue);
    });
  });

  test('SelectedRender defaults and copyWith', () {
    const render = SelectedRender(sources: {1});
    expect(render.tails, RenderTailRule.wrap);
    expect(render.mixFx, isFalse);
    expect(render.lengthBars, isNull);
    final chosen = render.copyWith(lengthBars: 4);
    expect(chosen.lengthBars, 4);
    expect(chosen.copyWith(clearLength: true).lengthBars, isNull);
    expect(
      const SelectedRender(sources: {1, 2}),
      const SelectedRender(sources: {2, 1}),
    );
  });

  group('render value types', () {
    test('SelectedRender copyWith keeps or replaces each field', () {
      const render = SelectedRender(sources: {0}, lengthBars: 2);
      expect(render.copyWith(), render);
      expect(render.copyWith(lengthBars: 8).lengthBars, 8);
      expect(
        render.copyWith(clearLength: true, lengthBars: 8).lengthBars,
        isNull,
      );
      final cut = render.copyWith(
        sources: {1, 3},
        tails: RenderTailRule.cut,
        mixFx: true,
      );
      expect(cut.sources, {1, 3});
      expect(cut.lengthBars, 2);
      expect(cut.tails, RenderTailRule.cut);
      expect(cut.mixFx, isTrue);
    });

    test('SelectedRender equality ignores source order and reads fields', () {
      const a = SelectedRender(sources: {1, 2}, lengthBars: 4);
      const b = SelectedRender(sources: {2, 1}, lengthBars: 4);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(const SelectedRender(sources: {1}, lengthBars: 4)));
      expect(a, isNot(const SelectedRender(sources: {1, 3}, lengthBars: 4)));
      expect(a, isNot(a.copyWith(clearLength: true)));
      expect(a, isNot(a.copyWith(tails: RenderTailRule.cut)));
      expect(a, isNot(a.copyWith(mixFx: true)));
      expect(
        a.toString(),
        'SelectedRender(sources: {1, 2}, lengthBars: 4, '
        'tails: RenderTailRule.wrap, mixFx: false)',
      );
    });

    test('SelectedRenderPlan equality covers every field and set', () {
      const plan = SelectedRenderPlan(
        frames: 96000,
        seconds: 2,
        commonCycle: true,
        beats: 4,
        bars: 1,
        pluginTracks: {1, 2},
        fadedTracks: {0},
        pendingTracks: {3},
        onceCutTracks: {4},
      );
      const same = SelectedRenderPlan(
        frames: 96000,
        seconds: 2,
        commonCycle: true,
        beats: 4,
        bars: 1,
        pluginTracks: {2, 1},
        fadedTracks: {0},
        pendingTracks: {3},
        onceCutTracks: {4},
      );
      expect(plan, same);
      expect(plan.hashCode, same.hashCode);
      expect(plan.tempoSet, isTrue);
      expect(
        plan,
        isNot(
          const SelectedRenderPlan(
            frames: 96000,
            seconds: 2,
            commonCycle: true,
            beats: 4,
            bars: 1,
            pluginTracks: {1, 2},
            fadedTracks: {0},
            pendingTracks: {3},
          ),
        ),
      );
      expect(
        const SelectedRenderPlan(frames: 1, seconds: 0, commonCycle: false),
        isNot(
          const SelectedRenderPlan(frames: 1, seconds: 0, commonCycle: true),
        ),
      );
      expect(
        plan.toString(),
        'SelectedRenderPlan(frames: 96000, seconds: 2.0, '
        'commonCycle: true, beats: 4.0, bars: 1.0, '
        'pluginTracks: {1, 2}, fadedTracks: {0}, '
        'pendingTracks: {3}, onceCutTracks: {4})',
      );
    });

    test('SelectedRenderPlan reads a zero sample rate as zero seconds', () {
      final plan = SelectedRenderPlan.fromEngine(
        const RenderPlan(
          frames: 480,
          method: RenderMethod.commonCycle,
          beatsMilli: 0,
          tempoSet: false,
        ),
        sampleRate: 0,
        beatsPerBar: 4,
      );
      expect(plan.seconds, 0);
      expect(plan.tempoSet, isFalse);
    });

    test('RenderProgress and RenderOutcome are values', () {
      const progress = RenderProgress(phase: RenderPhase.staging, permille: 5);
      expect(
        progress.hashCode,
        const RenderProgress(phase: RenderPhase.staging, permille: 5).hashCode,
      );
      expect(
        progress,
        isNot(const RenderProgress(phase: RenderPhase.rendering, permille: 5)),
      );
      expect(
        progress.toString(),
        'RenderProgress(phase: RenderPhase.staging, permille: 5)',
      );
      const outcome = RenderOutcome(result: EngineResult.ok, path: '/a.wav');
      expect(
        outcome.hashCode,
        const RenderOutcome(result: EngineResult.ok, path: '/a.wav').hashCode,
      );
      expect(
        outcome,
        isNot(const RenderOutcome(result: EngineResult.ok, cancelled: true)),
      );
      expect(
        outcome.toString(),
        'RenderOutcome(result: EngineResult.ok, path: /a.wav, '
        'cancelled: false)',
      );
    });
  });
}
