@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' show PumpedNativeEngine;
import 'package:segno_engine/segno_engine.dart' as le;

/// A Bounce through the real engine: two loops land as their exact sum on a
/// third track, Undo gives every sample back, and Redo repeats it.
void main() {
  late PumpedNativeEngine engine;
  late StreamController<void> ticks;
  late LooperRepository repository;
  late Timer pump;

  final a = Float32List.fromList([for (var i = 0; i < 16; i++) i + 1.0]);
  final b = Float32List.fromList([
    for (var i = 0; i < 24; i++) 100.0 * (i + 1),
  ]);
  double sum(int f) => a[f % 16] + b[f % 24];

  setUp(() {
    engine = PumpedNativeEngine();
    ticks = StreamController<void>.broadcast(sync: true);
    repository = LooperRepository(
      engine: engine,
      ticker: ticks.stream,
      renderPollInterval: const Duration(milliseconds: 1),
    );
    expect(
      repository.startEngine(
        const EngineConfig(inputChannels: 1, outputChannels: 2),
      ),
      EngineResult.ok,
    );
    engine.pump(frames: 0);
    expect(engine.setLooperMode(le.LooperMode.free), le.EngineResult.ok);
    engine.pump(frames: 0);
    expect(engine.importTrack(0, a), le.EngineResult.ok);
    expect(engine.importTrack(1, b), le.EngineResult.ok);
    expect(engine.commitSession(0, loopBeats: 0), le.EngineResult.ok);
    engine.pump(frames: 0);
    // The callback, without moving any playhead.
    pump = Timer.periodic(
      const Duration(milliseconds: 1),
      (_) => engine.pump(frames: 0),
    );
  });

  tearDown(() async {
    pump.cancel();
    await repository.dispose();
    await ticks.close();
  });

  void expectSamples(int channel, int lane, double Function(int) at, int n) {
    final samples = engine.exportTrackLane(channel, lane);
    expect(samples, hasLength(n));
    for (var f = 0; f < n; f++) {
      expect(samples[f], at(f), reason: 'track $channel lane $lane frame $f');
    }
  }

  void expectBounced() {
    final tracks = engine.snapshot().tracks;
    expect(tracks[0].state, le.TrackState.empty);
    expect(tracks[1].state, le.TrackState.empty);
    expectSamples(2, 0, sum, 48);
    expectSamples(2, 1, sum, 48);
    expect(repository.laneCount(2), 2);
  }

  test('two loops land as their sum; Undo and Redo are exact', () async {
    final begun = repository.bounce(
      const SelectedRender(sources: {0, 1}, tails: RenderTailRule.cut),
      destination: 2,
      keepSources: false,
    );
    expect(begun.result, EngineResult.ok);
    expect(await begun.run!.outcome, const BounceOutcome(result: .ok));
    expectBounced();

    // From a cleared source: it is one step for all three tracks.
    expect(
      repository.bounceStep(channel: 0, redo: false),
      const BounceStep(destination: 2, sources: {0, 1}, ready: true),
    );
    expect(await repository.undoBounce(channel: 0), EngineResult.ok);
    expect(engine.snapshot().tracks[2].state, le.TrackState.empty);
    expectSamples(0, 0, (f) => a[f], 16);
    expectSamples(1, 0, (f) => b[f], 24);

    expect(await repository.redoBounce(channel: 2), EngineResult.ok);
    expectBounced();

    expect(await repository.undoBounce(channel: 2), EngineResult.ok);
    expectSamples(0, 0, (f) => a[f], 16);
    expectSamples(1, 0, (f) => b[f], 24);
  });

  test('a take the result replaces comes back exactly', () async {
    await repository.settleMixSettings(); // the start's own
    expect(repository.setVolume(0.5), EngineResult.ok);
    await repository.settleMixSettings();
    final run = repository
        .bounce(
          const SelectedRender(sources: {0, 1}, tails: RenderTailRule.cut),
          destination: 0,
          keepSources: false,
        )
        .run!;
    expect((await run.outcome).landed, isTrue);
    expectSamples(0, 0, (f) => 0.5 * a[f % 16] + b[f % 24], 48);
    expect(engine.snapshot().tracks[0].volume, 1);
    expect(engine.snapshot().tracks[1].state, le.TrackState.empty);

    expect(await repository.undoBounce(channel: 1), EngineResult.ok);
    expectSamples(0, 0, (f) => a[f], 16);
    expectSamples(1, 0, (f) => b[f], 24);
    expect(engine.snapshot().tracks[0].volume, 0.5);
  });
}
