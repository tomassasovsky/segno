@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/segno_engine.dart' show PumpedNativeEngine;

/// Track start and Track stop (SEG-201) from the repository to the engine.
void main() {
  late PumpedNativeEngine engine;
  late LooperRepository repository;
  late StreamController<void> ticks;

  setUp(() async {
    engine = PumpedNativeEngine();
    ticks = StreamController<void>.broadcast(sync: true);
    repository = LooperRepository(engine: engine, ticker: ticks.stream);
    expect(
      repository.startEngine(
        const EngineConfig(
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 1000,
        ),
      ),
      EngineResult.ok,
    );
    engine.pump(frames: 0);
    expect(await repository.settleMixSettings(), EngineResult.ok);
    for (final channel in [0, 1]) {
      expect(
        engine.importTrack(channel, Float32List.fromList(List.filled(100, .5))),
        le.EngineResult.ok,
      );
    }
    expect(engine.commitSession(100, loopBeats: 0), le.EngineResult.ok);
    expect(engine.play(), le.EngineResult.ok);
    expect(engine.play(channel: 1), le.EngineResult.ok);
    engine.pump(frames: 20);
  });
  tearDown(() async {
    await repository.dispose();
    await ticks.close();
  });

  Track track(int channel) => repository.lastState.tracks[channel];

  test('an aligned play waits for the top and an immediate one does not', () {
    expect(
      repository.stopTrackWhen(TrackStop.now, channel: 1),
      EngineResult.ok,
    );
    engine.pump(frames: 10);
    expect(track(1).state, TrackState.stopped);
    expect(track(0).state, TrackState.playing);
    expect(repository.play(channel: 1, aligned: true), EngineResult.ok);
    engine.pump(frames: 35);
    expect(track(1).state, TrackState.stopped);
    expect(track(1).wait, TrackWait.start);
    expect(track(1).waitProgress, closeTo(.5, .02));
    engine.pump(frames: 35);
    expect(track(1).state, TrackState.playing);
    expect(track(1).wait, isNull);
    expect(
      repository.stopTrackWhen(TrackStop.now, channel: 1),
      EngineResult.ok,
    );
    engine.pump(frames: 10);
    expect(repository.play(channel: 1), EngineResult.ok);
    engine.pump(frames: 0);
    expect(track(1).state, TrackState.playing);
  });

  test('a stop waits for the pass or the fade, and a play calls it off', () {
    expect(
      repository.stopTrackWhen(TrackStop.end, channel: 1),
      EngineResult.ok,
    );
    engine.pump(frames: 40);
    expect(track(1).wait, TrackWait.end);
    engine.pump(frames: 40);
    expect(track(1).state, TrackState.stopped);

    expect(repository.play(channel: 1), EngineResult.ok);
    expect(
      repository.stopTrackWhen(TrackStop.fade, channel: 1, fadeSeconds: .1),
      EngineResult.ok,
    );
    engine.pump(frames: 256);
    expect(track(1).wait, TrackWait.fade);
    expect(track(1).fade.target, 1);
    expect(repository.play(channel: 1), EngineResult.ok);
    engine.pump(frames: 0);
    expect(track(1).wait, isNull);
    expect(track(1).state, TrackState.playing);
  });

  test('with nothing else heard, a stop at once stops every track and one '
      'that waits stops alone', () {
    expect(
      repository.stopTrackWhen(TrackStop.end, last: true),
      EngineResult.ok,
    );
    engine.pump(frames: 80);
    expect(track(0).state, TrackState.stopped);
    expect(track(1).state, TrackState.playing);
    expect(
      repository.stopTrackWhen(TrackStop.now, channel: 1, last: true),
      EngineResult.ok,
    );
    engine.pump(frames: 1);
    expect(track(1).state, TrackState.stopped);
    expect(repository.play(channel: 1), EngineResult.ok);
    expect(repository.play(), EngineResult.ok);
    engine.pump(frames: 1);
    expect(
      repository.stopTrackWhen(TrackStop.now, last: true),
      EngineResult.ok,
    );
    engine.pump(frames: 1);
    expect(track(0).state, TrackState.stopped);
    expect(track(1).state, TrackState.stopped);
  });
}
