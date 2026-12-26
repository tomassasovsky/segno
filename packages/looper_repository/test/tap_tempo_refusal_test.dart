import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;

import 'helpers/fake_audio_engine.dart';

class _Engine extends FakeAudioEngine {
  le.EngineResult tap = le.EngineResult.ok;

  @override
  le.EngineResult tapTempo() => tap;
}

/// SEG-293: a tempo tap that did nothing is reported once, whether the tap
/// was refused at once or the callback refused the tapped tempo.
void main() {
  late _Engine engine;
  late StreamController<void> ticks;
  late LooperRepository repository;
  late List<EngineResult> reported;

  Future<void> poll(int count) async {
    engine.nextSnapshot = engine.nextSnapshot.copyWith(tapTempoRefusals: count);
    ticks.add(null);
    await Future<void>.delayed(Duration.zero);
  }

  setUp(() {
    engine = _Engine();
    // A count already standing when the repository first looks is not news.
    engine.nextSnapshot = engine.nextSnapshot.copyWith(tapTempoRefusals: 3);
    ticks = StreamController<void>.broadcast(sync: true);
    repository = LooperRepository(engine: engine, ticker: ticks.stream);
    reported = [];
    final refusals = repository.tapTempoRefusals.listen(reported.add);
    // The poll runs while the state is observed.
    final state = repository.looperState.listen((_) {});
    addTearDown(refusals.cancel);
    addTearDown(state.cancel);
  });
  tearDown(() async {
    await repository.dispose();
    await ticks.close();
  });

  test('reports each rise of the engine count; the first read is the '
      'baseline', () async {
    expect(repository.startEngine(const EngineConfig()).isOk, isTrue);
    await poll(3);
    expect(reported, isEmpty);
    await poll(4);
    await poll(4);
    expect(reported, [EngineResult.capacity]);
    // A lower count is a new engine.
    await poll(0);
    expect(reported, hasLength(1));
    await poll(1);
    expect(reported, hasLength(2));
  });

  test('reports what the tap itself answered, and nothing for a tap that '
      'landed', () async {
    expect(repository.tapTempo(), EngineResult.ok);
    engine.tap = le.EngineResult.notRunning;
    expect(repository.tapTempo(), EngineResult.notRunning);
    await Future<void>.delayed(Duration.zero);
    expect(reported, [EngineResult.notRunning]);
  });
}
