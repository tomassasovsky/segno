import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/testing.dart';

import 'helpers/fake_audio_engine.dart';

void main() {
  late FakeAudioEngine engine;
  late le.OpenMidiOutputs outputs;
  late LooperRepository repository;

  setUp(() {
    engine = FakeAudioEngine();
    outputs = le.OpenMidiOutputs();
    repository = LooperRepository(
      engine: engine,
      ticker: const Stream.empty(),
      midiOutputs: outputs,
    );
    addTearDown(repository.dispose);
  });

  le.MidiOutputClient client() {
    final client = le.MidiOutputClient(
      bindings: FakeMidiOutputBindings(),
      outputs: outputs,
    );
    addTearDown(client.dispose);
    return client;
  }

  test('an output is attached while it is open, and keeps its slot and its '
      'settings while it is away', () {
    const clock = ClockOutput(clock: true, offsetMs: 3);
    repository.setClockOutputs(const {
      'a': clock,
      'b': ClockOutput(clock: true),
    });
    expect(engine.simulatedOutputs, isEmpty);
    expect(engine.simulatedOutputConfigs[0]!.offsetMs, 3);

    final b = client()..open('b');
    expect(engine.simulatedOutputs.keys, [1]);
    b.close();
    expect(engine.simulatedOutputs, isEmpty);
    b.open('b');
    expect(engine.simulatedOutputs[1], outputs.byDevice['b']);
  });

  test('an output sent nothing leaves the engine and frees its slot', () {
    client().open('a');
    client().open('b');
    repository.setClockOutputs(const {
      'a': ClockOutput(clock: true),
      'b': ClockOutput(thru: true),
    });
    expect(engine.simulatedOutputs.keys, unorderedEquals([0, 1]));

    repository.setClockOutputs(const {
      'a': ClockOutput(playStop: true),
      'b': ClockOutput(thru: true),
    });
    expect(engine.simulatedOutputs.keys, [1]);
    expect(engine.simulatedOutputConfigs[0], const le.ClockOutputConfig());

    client().open('c');
    repository.setClockOutputs(const {
      'b': ClockOutput(thru: true),
      'c': ClockOutput(clock: true),
    });
    expect(engine.simulatedOutputs[0], outputs.byDevice['c']);
  });

  test('outputs past the last slot are sent nothing', () {
    repository.setClockOutputs({
      for (var i = 0; i <= kMaxClockOutputs; i++)
        'd$i': const ClockOutput(clock: true),
    });
    expect(engine.simulatedOutputConfigs, hasLength(kMaxClockOutputs));
  });
}
