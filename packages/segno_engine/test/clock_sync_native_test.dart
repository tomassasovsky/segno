import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart';

/// `ClockSync` against the engine library: every call resolves, and the
/// snapshot reads back what was set.
void main() {
  late PumpedNativeEngine engine;
  setUp(() {
    engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    expect(engine.start(const EngineConfig()), EngineResult.ok);
    engine.pump(frames: 0);
  });

  test('a source is applied under the number of its request, and owns the '
      'tempo', () {
    expect(engine.snapshot().clockSync, ClockSyncSnapshot.initial);
    const external = ClockSyncVector(
      sourcePort: 3,
      followTransport: true,
      lossPolicy: ClockLossPolicy.stopLoops,
    );
    expect(engine.setClockSync(external), (
      result: EngineResult.ok,
      request: 1,
    ));
    expect(engine.setClockSync(const ClockSyncVector(sourcePort: 99)), (
      result: EngineResult.invalid,
      request: 0,
    ));
    engine.pump(frames: 64);
    final waiting = engine.snapshot().clockSync;
    expect(waiting.state, ClockState.waiting);
    expect(waiting.applied, external);
    expect(waiting.receipt, 1);
    expect(engine.setTempo(100), EngineResult.externalClock);

    expect(engine.setClockSync(const ClockSyncVector()).request, 2);
    engine.pump(frames: 64);
    expect(engine.snapshot().clockSync.applied, const ClockSyncVector());
    expect(engine.setTempo(100), EngineResult.ok);
  });

  test('an output takes its settings before it is attached, and only an open '
      'one attaches', () {
    expect(
      engine.setClockOutput(
        0,
        const ClockOutputConfig(clock: true, playStop: true, offsetMs: -10),
      ),
      EngineResult.ok,
    );
    expect(
      engine.setClockOutput(0, const ClockOutputConfig(offsetMs: 11)),
      EngineResult.invalid,
    );
    expect(
      engine.setClockOutput(0, const ClockOutputConfig(thru: true)),
      EngineResult.ok,
    );
    expect(engine.detachMidiOutput(0), EngineResult.ok);
    final outputs = OpenMidiOutputs();
    final client = openNativeMidiOutputClient(outputs);
    addTearDown(client.dispose);
    client.enumerate();
    expect(client.open('segno-no-such-port'), isNot(0));
    expect(outputs.byDevice, isEmpty);
    client.close();
  });
}
