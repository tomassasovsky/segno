import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;

import 'helpers/fake_audio_engine.dart';

void main() {
  late FakeAudioEngine engine;
  late StreamController<void> ticks;
  late LooperRepository repository;

  setUp(() {
    engine = FakeAudioEngine();
    ticks = StreamController<void>.broadcast(sync: true);
    repository = LooperRepository(engine: engine, ticker: ticks.stream);
    final states = repository.looperState.listen((_) {});
    addTearDown(() async {
      await states.cancel();
      await repository.dispose();
      await ticks.close();
    });
    expect(repository.startEngine(const EngineConfig()), EngineResult.ok);
  });

  test('the transport carries what the engine reports of the clock', () {
    for (final state in le.ClockState.values) {
      engine.simulatedClock = le.ClockSyncSnapshot(
        state: state,
        bpm: 120.5,
        outOfRange: true,
        tempoHeld: true,
        losses: 1,
        cutFrames: 2,
        detaches: 3,
        songPositionsRefused: 4,
      );
      ticks.add(null);
      expect(
        repository.state.transport.clock,
        ClockStatus(
          state: ClockState.values.byName(state.name),
          bpm: 120.5,
          outOfRange: true,
          tempoHeld: true,
          losses: 1,
          cutFrames: 2,
          detaches: 3,
          songPositionsRefused: 4,
        ),
      );
    }
  });

  test('a refused source leaves the one in force', () async {
    engine.clockSyncRefusal = le.EngineResult.syncLocked;
    expect(
      repository.setClockSettings(const ClockSettings(sourcePort: 1)),
      EngineResult.syncLocked,
    );
    expect(repository.clockSettings, const ClockSettings());
  });

  test('a Session opened while the loops follow a clock says once that its '
      'tempo was not applied', () async {
    final skipped = <double>[];
    final subscription = repository.sessionTempoSkipped.listen(skipped.add);
    addTearDown(subscription.cancel);
    const external = ClockSettings(sourcePort: 1);
    expect(repository.setClockSettings(external), EngineResult.ok);
    expect(await repository.settleClockSettings(), EngineResult.ok);
    engine.simulatedClock = le.ClockSyncSnapshot(
      state: le.ClockState.synced,
      applied: engine.simulatedClock.applied,
      receipt: engine.simulatedClock.receipt,
    );
    await repository.applySession(
      const SessionRig(tempoBpm: 96, tempoSource: TempoSource.manual),
    );
    await pumpEventQueue();
    expect(skipped, [96]);
    expect(await repository.settleClockSettings(), EngineResult.ok);
    expect(engine.simulatedClock.applied.sourcePort, 1);
  });

  test('a source refused at the start is asked for again', () async {
    repository.stopEngine();
    const external = ClockSettings(sourcePort: 1);
    expect(repository.setClockSettings(external), EngineResult.ok);
    engine.clockSyncRefusal = le.EngineResult.syncLocked;
    expect(repository.startEngine(const EngineConfig()), EngineResult.ok);
    ticks.add(null);
    expect(engine.simulatedClock.applied.sourcePort, isNull);
    engine.clockSyncRefusal = null;
    ticks.add(null);
    expect(await repository.settleClockSettings(), EngineResult.ok);
    expect(engine.simulatedClock.applied.sourcePort, 1);
    final asked = engine.simulatedClock.receipt;
    ticks.add(null);
    expect(engine.simulatedClock.receipt, asked);
  });

  test('a source refused while a Session loads is taken on the last state '
      'the load publishes', () async {
    const external = ClockSettings(sourcePort: 1);
    final answers = <EngineResult>[];
    final states = repository.looperState.listen((_) {
      if (answers.lastOrNull != EngineResult.ok) {
        answers.add(repository.setClockSettings(external));
      }
    });
    addTearDown(states.cancel);
    final load = repository.applySession(const SessionRig());
    expect(repository.setClockSettings(external), EngineResult.notReady);
    await load;
    await pumpEventQueue();
    expect(answers.lastOrNull, EngineResult.ok);
    expect(await repository.settleClockSettings(), EngineResult.ok);
    expect(engine.simulatedClock.applied.sourcePort, 1);
  });

  test('a reopen restores the tempo the clock set, also once Segno sets the '
      'tempo again', () async {
    const external = ClockSettings(sourcePort: 1);
    expect(repository.setTempo(100), EngineResult.ok);
    await repository.settleClockSettings();
    expect(repository.setClockSettings(external), EngineResult.ok);
    expect(await repository.settleClockSettings(), EngineResult.ok);
    engine.nextSnapshot = engine.nextSnapshot.copyWith(
      tempoBpm: 120,
      tempoSource: le.TempoSource.external,
    );
    expect(
      repository.applyAudioConfig(const EngineConfig(bufferFrames: 256)).status,
      AudioApplyStatus.applied,
    );
    expect(engine.tempoRestores.last.bpm, 120);
    expect(engine.tempoRestores.last.source, le.TempoSource.manual);
    expect(await repository.settleClockSettings(), EngineResult.ok);

    engine.nextSnapshot = engine.nextSnapshot.copyWith(tempoBpm: 130);
    expect(repository.setClockSettings(const ClockSettings()), EngineResult.ok);
    expect(await repository.settleClockSettings(), EngineResult.ok);
    engine.nextSnapshot = engine.nextSnapshot.copyWith(
      tempoSource: le.TempoSource.manual,
    );
    expect(
      repository.applyAudioConfig(const EngineConfig()).status,
      AudioApplyStatus.applied,
    );
    expect(engine.tempoRestores.last.bpm, 130);
  });
}
