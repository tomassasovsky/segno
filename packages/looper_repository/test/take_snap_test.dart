import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/segno_engine.dart' show TrackSnapshot;

import 'helpers/fake_audio_engine.dart';

/// SEG-226: the engine counts free first takes whose close snapped to their
/// own beat; the repository reports each increase once per track.
void main() {
  late FakeAudioEngine engine;
  late StreamController<void> ticks;
  late LooperRepository repository;

  void publish(List<int> counts) =>
      engine.nextSnapshot = engine.nextSnapshot.copyWith(
        tracks: [
          for (final count in counts)
            TrackSnapshot(
              state: le.TrackState.playing,
              volume: 1,
              muted: false,
              lengthFrames: 48000,
              undoDepth: 1,
              rms: 0,
              peak: 0,
              takeSnaps: count,
            ),
        ],
      );

  Future<void> poll() async {
    ticks.add(null);
    await Future<void>.delayed(Duration.zero);
  }

  setUp(() {
    engine = FakeAudioEngine();
    ticks = StreamController<void>.broadcast(sync: true);
    repository = LooperRepository(engine: engine, ticker: ticks.stream);
  });
  tearDown(() async {
    await repository.dispose();
    await ticks.close();
  });

  test('reports each snapped take once per track; the first read is the '
      'baseline', () async {
    final reported = <int>[];
    final sub = repository.takeSnaps.listen(reported.add);
    addTearDown(sub.cancel);
    final state = repository.looperState.listen((_) {});
    addTearDown(state.cancel);
    publish([2, 0]);
    expect(repository.startEngine(const EngineConfig()).isOk, isTrue);
    await poll();
    expect(reported, isEmpty);
    publish([3, 0]);
    await poll();
    expect(reported, [0]);
    await poll();
    expect(reported, [0]);
    publish([3, 1]);
    await poll();
    expect(reported, [0, 1]);
    // A lower count is a new engine: only the baseline moves.
    publish([0, 1]);
    await poll();
    expect(reported, [0, 1]);
  });
}
