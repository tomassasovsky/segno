import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';

import 'helpers/fake_audio_engine.dart';

/// SEG-73: the engine counts the damaged signals each output met; the
/// repository reports the outputs whose count rose, together.
void main() {
  late FakeAudioEngine engine;
  late StreamController<void> ticks;
  late LooperRepository repository;

  Future<void> poll(List<int> counts) async {
    engine.nextSnapshot = engine.nextSnapshot.copyWith(
      outputFaultCounts: counts,
    );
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

  test('reports the outputs whose count rose, once per rise; the first read '
      'is the baseline', () async {
    final reported = <List<int>>[];
    final sub = repository.outputFaults.listen(reported.add);
    addTearDown(sub.cancel);
    // The poll runs while the state is observed.
    final state = repository.looperState.listen((_) {});
    addTearDown(state.cancel);
    engine.nextSnapshot = engine.nextSnapshot.copyWith(
      outputFaultCounts: [3, 0],
    );
    expect(repository.startEngine(const EngineConfig()).isOk, isTrue);
    await poll([3, 0]);
    expect(reported, isEmpty);
    await poll([4, 1]);
    await poll([4, 1]);
    expect(reported, [
      [0, 1],
    ]);
    // A lower count is a new engine: only the baseline moves.
    await poll([0, 1]);
    expect(reported, hasLength(1));
    await poll([1, 1]);
    expect(reported.last, [0]);
    // A fault met before a reopen is not the new device's.
    engine.nextSnapshot = engine.nextSnapshot.copyWith(
      outputFaultCounts: [2, 1],
    );
    expect(repository.startEngine(const EngineConfig()).isOk, isTrue);
    await poll([2, 1]);
    expect(reported, hasLength(2));
    await poll([3, 1]);
    expect(reported, hasLength(3));
  });
}
