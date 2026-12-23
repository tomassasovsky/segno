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

  Future<void> polls() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
      ticks.add(null);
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
      repository.latestBounce(redo: false),
      isA<({BounceRecord bounce, bool ready})>()
          .having((it) => it.bounce.destination, 'destination', 2)
          .having((it) => it.bounce.plan?.frames, 'frames', 48)
          .having((it) => it.ready, 'ready', isTrue),
    );
    await polls();
    expect(repository.latestBounce(redo: false), isNotNull);
    expect(await repository.undoBounce(channel: 0), EngineResult.ok);
    expect(engine.snapshot().tracks[2].state, le.TrackState.empty);
    expectSamples(0, 0, (f) => a[f], 16);
    expectSamples(1, 0, (f) => b[f], 24);

    expect(repository.latestBounce(redo: false), isNull);
    expect(repository.latestBounce(redo: true)?.ready, isTrue);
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

  group('waiting for the tail of what it replaces', () {
    late Future<BounceOutcome> outcome;

    // The callback moves no playhead, so the wait lasts until frames pass.
    setUp(() async {
      Future<BounceOutcome> bounce({required bool keep}) => repository
          .bounce(
            const SelectedRender(sources: {0, 1}, tails: RenderTailRule.cut),
            destination: 2,
            keepSources: keep,
          )
          .run!
          .outcome;
      await repository.settleMixSettings();
      expect((await bounce(keep: true)).landed, isTrue);
      expect(repository.setVolume(0.5, channel: 2), EngineResult.ok);
      expect(
        repository.setLaneEffects(
          channel: 2,
          lane: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        ),
        EngineResult.ok,
      );
      await repository.settleMixSettings();
      expect(await repository.settleFxRecipes(), EngineResult.ok);
      repository
        ..play()
        ..play(channel: 1)
        ..play(channel: 2);
      await polls();
      expect(engine.snapshot().tracks[2].state, le.TrackState.playing);
      outcome = bounce(keep: false);
      while (engine.snapshot().tracks[2].state == le.TrackState.playing) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
    });

    test('an output and another track reach the engine at once', () async {
      final mix = repository.mixSettingsSnapshot;
      expect(
        repository.applyMixSettings(
          mix.copyWith(
            trackLevels: {...mix.trackLevels, 4: 0.25},
            outputSetup: mix.outputSetup.withBus(
              0,
              mix.outputSetup.of(0).copyWith(level: 0.4),
            ),
          ),
        ),
        EngineResult.ok,
      );
      expect(await repository.settleMixSettings(), EngineResult.ok);
      expect(engine.snapshot().tracks[4].volume, 0.25);
      expect(engine.snapshot().outputLevels.first, closeTo(0.4, 1e-6));
      // Still on its way.
      expect(repository.setVolume(0.3, channel: 2), EngineResult.notReady);

      for (var s = 0; s < 9; s++) {
        engine.pump(frames: 48000);
      }
      expect((await outcome).landed, isTrue);
      final tracks = engine.snapshot().tracks;
      expect(tracks[2].volume, 1);
      expect(tracks[4].volume, 0.25);
      expect(repository.mixSettingsSnapshot.trackLevels[2] ?? 1, 1);
      expect(repository.laneCount(2), 2);
    });

    test('a mute and a Clear on its tracks go first', () async {
      expect(
        repository.setLaneMute(muted: true, channel: 1, lane: 0),
        EngineResult.ok,
      );
      expect(repository.clear(), EngineResult.ok);
      expect((await outcome).result, EngineResult.tracksChanged);
      await polls();
      final tracks = engine.snapshot().tracks;
      expect(tracks[0].state, le.TrackState.empty);
      expect(tracks[1].lanes.first.muted, isTrue);
      expect(tracks[2].state, le.TrackState.playing);
      expect(tracks[2].volume, 0.5);
      expect(repository.undo(), EngineResult.ok);
      await polls();
      expectSamples(0, 0, (f) => a[f], 16);
      expectSamples(1, 0, (f) => b[f], 24);
    });
  });

  test('the track takes edits, Undo and Record after a Bounce', () async {
    final drive = BuiltInEffect(type: TrackEffectType.drive);
    expect(
      repository.setLaneEffects(channel: 2, lane: 0, effects: [drive]),
      EngineResult.ok,
    );
    expect(await repository.settleFxRecipes(), EngineResult.ok);
    final run = repository
        .bounce(
          const SelectedRender(sources: {0, 1}, tails: RenderTailRule.cut),
          destination: 2,
          keepSources: false,
        )
        .run!;
    expect((await run.outcome).landed, isTrue);
    expect(repository.fxRecipesSettled, isTrue);
    expect(
      repository.setLaneEffects(channel: 2, lane: 0, effects: [drive]),
      EngineResult.ok,
    );
    expect(await repository.settleFxRecipes(), EngineResult.ok);
    expect(await repository.undoBounce(channel: 2), EngineResult.ok);
    expect(repository.laneEffects(2, 0), hasLength(1));
    expect(repository.fxRecipesSettled, isTrue);
    expect(await repository.redoBounce(channel: 2), EngineResult.ok);
    expectBounced();
  });

  test('a take cleared before the Bounce comes back with its chain', () async {
    // The app's listener: a poll finishes an Undo that waits for its chain.
    final sub = repository.looperState.listen((_) {});
    addTearDown(sub.cancel);
    final drive = BuiltInEffect(type: TrackEffectType.drive);
    expect(
      repository.setLaneEffects(channel: 0, lane: 0, effects: [drive]),
      EngineResult.ok,
    );
    expect(await repository.settleFxRecipes(), EngineResult.ok);
    expect(repository.clear(), EngineResult.ok);
    final run = repository
        .bounce(
          const SelectedRender(sources: {1}, tails: RenderTailRule.cut),
          destination: 0,
          keepSources: true,
        )
        .run!;
    expect((await run.outcome).landed, isTrue);
    expect(repository.laneEffects(0, 0), isEmpty);

    // The result is cleared too, then all three steps are undone.
    expect(repository.clear(), EngineResult.ok);
    for (var step = 0; step < 3; step++) {
      await polls();
      expect(repository.undo(), EngineResult.ok, reason: 'step $step');
    }
    await polls();
    expectSamples(0, 0, (f) => a[f], 16);
    expect(repository.laneEffects(0, 0), hasLength(1));
  });
}
