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

  void publish(
    List<int> counts, {
    int undos = 0,
    int length = 48000,
    int undoDepth = 1,
  }) => engine.nextSnapshot = engine.nextSnapshot.copyWith(
    tracks: [
      for (final count in counts)
        TrackSnapshot(
          state: le.TrackState.playing,
          volume: 1,
          muted: false,
          lengthFrames: length,
          undoDepth: undoDepth,
          rms: 0,
          peak: 0,
          takeSnaps: count,
          takeSnapUndos: undos,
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
    final reported = <TakeSnap>[];
    final sub = repository.takeSnaps.listen(reported.add);
    addTearDown(sub.cancel);
    publish([2, 0]);
    final state = repository.looperState.listen((_) {});
    addTearDown(state.cancel);
    expect(repository.startEngine(const EngineConfig()).isOk, isTrue);
    await poll();
    expect(reported, isEmpty);
    publish([3, 0]);
    await poll();
    expect(reported, [(channel: 0, undoKeepsPress: false)]);
    await poll();
    expect(reported, [(channel: 0, undoKeepsPress: false)]);
    publish([3, 1]);
    await poll();
    expect(reported, [
      (channel: 0, undoKeepsPress: false),
      (channel: 1, undoKeepsPress: false),
    ]);
    // A lower count is a new engine: only the baseline moves.
    publish([0, 1]);
    await poll();
    expect(reported, [
      (channel: 0, undoKeepsPress: false),
      (channel: 1, undoKeepsPress: false),
    ]);
  });

  test('says whether Undo returns the take as pressed', () async {
    final reported = <TakeSnap>[];
    final sub = repository.takeSnaps.listen(reported.add);
    addTearDown(sub.cancel);
    final state = repository.looperState.listen((_) {});
    addTearDown(state.cancel);
    publish([0]);
    expect(repository.startEngine(const EngineConfig()).isOk, isTrue);
    await poll();
    publish([1], undos: 1);
    await poll();
    // The next take runs on into an overdub: no such Undo.
    publish([2], undos: 1);
    await poll();
    expect(reported, [
      (channel: 0, undoKeepsPress: true),
      (channel: 0, undoKeepsPress: false),
    ]);
  });

  // The engine settles a trim in whichever snapshot comes first, and the
  // repository takes them outside its poll too (before a Record, say).
  test('says nothing of a loop cleared before the poll, nor later', () async {
    final reported = <TakeSnap>[];
    final sub = repository.takeSnaps.listen(reported.add);
    addTearDown(sub.cancel);
    final state = repository.looperState.listen((_) {});
    addTearDown(state.cancel);
    publish([0]);
    expect(repository.startEngine(const EngineConfig()).isOk, isTrue);
    await poll();
    publish([1], undos: 1, length: 0, undoDepth: 0);
    await poll();
    publish([1], undos: 1);
    await poll();
    expect(reported, isEmpty);
  });

  test('promises no Undo that is gone before the poll', () async {
    final reported = <TakeSnap>[];
    final sub = repository.takeSnaps.listen(reported.add);
    addTearDown(sub.cancel);
    final state = repository.looperState.listen((_) {});
    addTearDown(state.cancel);
    publish([0]);
    expect(repository.startEngine(const EngineConfig()).isOk, isTrue);
    await poll();
    publish([1], undos: 1, undoDepth: 0);
    await poll();
    expect(reported, [(channel: 0, undoKeepsPress: false)]);
  });
}
