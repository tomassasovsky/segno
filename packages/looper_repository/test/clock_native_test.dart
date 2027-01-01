@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' show PumpedNativeEngine;
import 'package:segno_engine/segno_engine.dart' as le;

/// One 4/4 bar at 120 BPM at 8 kHz; 20000 frames at 96 BPM.
const _rate = 8000;
const _bar = 16000;
const _bar96 = 20000;

const _config = EngineConfig(
  sampleRate: _rate,
  inputChannels: 1,
  outputChannels: 1,
  maxLoopFrames: 4 * _bar,
);

const _external = ClockSettings(
  sourcePort: 2,
  followTransport: true,
  lossPolicy: ClockLossPolicy.stopLoops,
);

/// The MIDI clock settings on the actual engine, with no device attached: a
/// source that is not connected waits.
void main() {
  late PumpedNativeEngine engine;
  late LooperRepository repository;
  late StreamController<void> ticks;
  late Timer callback;

  setUp(() {
    engine = PumpedNativeEngine();
    ticks = StreamController<void>.broadcast(sync: true);
    repository = LooperRepository(engine: engine, ticker: ticks.stream);
    expect(repository.startEngine(_config), EngineResult.ok);
    callback = Timer.periodic(
      const Duration(milliseconds: 1),
      (_) => engine.pump(frames: 0),
    );
    final states = repository.looperState.listen((_) {});
    addTearDown(states.cancel);
  });
  tearDown(() async {
    callback.cancel();
    await repository.dispose();
    await ticks.close();
  });

  Future<EngineResult> select(ClockSettings settings) async {
    // The start replays the settings, and is answered first.
    await repository.settleClockSettings();
    final result = repository.setClockSettings(settings);
    return result.isOk ? await repository.settleClockSettings() : result;
  }

  SessionRig rig({double recorded = 0}) => SessionRig(
    baseLengthFrames: _bar96,
    loopBars: 1,
    tempoBpm: 96,
    tempoSource: TempoSource.manual,
    recordedTempoBpm: recorded,
    recordedLengthFrames: recorded > 0 ? _bar : 0,
    tracks: [
      SessionRigTrack(
        channel: 0,
        fadeAmount: 1,
        reversed: false,
        spanFrames: recorded > 0 ? _bar : 0,
        lanes: [
          SessionRigLane(
            lane: 0,
            layers: [
              RecordedSamples(Float32List(recorded > 0 ? _bar : _bar96)),
            ],
            volume: 1,
            muted: false,
            outputMask: 1,
            inputChannel: 0,
          ),
        ],
      ),
    ],
  );

  test('a source that is not connected is selected and waits', () async {
    expect(await select(_external), EngineResult.ok);
    ticks.add(null);
    expect(repository.clockSettings, _external);
    expect(repository.state.transport.clock.state, ClockState.waiting);
    expect(repository.setTempo(100), EngineResult.externalClock);
    expect(await select(const ClockSettings()), EngineResult.ok);
    ticks.add(null);
    expect(repository.state.transport.clock.state, ClockState.internal);
    expect(repository.setTempo(100), EngineResult.ok);
  });

  test('the source is locked while a track records; the rest is not', () async {
    expect(await select(_external), EngineResult.ok);
    // Overdub on a loop: a first Record would wait for the clock.
    await repository.applySession(rig());
    expect(repository.play(), EngineResult.ok);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(repository.record(), EngineResult.ok);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(engine.snapshot().tracks[0].state, le.TrackState.overdubbing);
    expect(await select(const ClockSettings()), EngineResult.syncLocked);
    expect(repository.clockSettings, _external);
    expect(await select(const ClockSettings(sourcePort: 2)), EngineResult.ok);
  });

  for (final (name, recorded) in [('plain', 0.0), ('retimed', 120.0)]) {
    test('a $name Session opens at its own tempo while the source waits, and '
        'the source is selected again after it', () async {
      final skipped = <double>[];
      final subscription = repository.sessionTempoSkipped.listen(skipped.add);
      addTearDown(subscription.cancel);
      expect(await select(_external), EngineResult.ok);

      await repository.applySession(rig(recorded: recorded));

      expect(await repository.settleClockSettings(), EngineResult.ok);
      final snapshot = engine.snapshot();
      expect(snapshot.masterLengthFrames, _bar96);
      expect(snapshot.tempoBpm, 96);
      expect(snapshot.recordedTempoBpm, recorded > 0 ? recorded : 96);
      expect(snapshot.clockSync.applied.sourcePort, 2);
      expect(repository.clockSettings, _external);
      expect(skipped, isEmpty);
    });
  }

  test('a Session that fails to open leaves the source selected', () async {
    expect(await select(_external), EngineResult.ok);
    final broken = SessionRig(
      // Not what one bar at 120 comes to at 96: the retime is refused.
      baseLengthFrames: _bar96 - 500,
      loopBars: 1,
      tempoBpm: 96,
      tempoSource: TempoSource.manual,
      recordedTempoBpm: 120,
      recordedLengthFrames: _bar,
      tracks: rig(recorded: 120).tracks,
    );
    await expectLater(repository.applySession(broken), throwsStateError);
    ticks.add(null);
    expect(await repository.settleClockSettings(), EngineResult.ok);
    expect(engine.snapshot().clockSync.applied.sourcePort, 2);
  });

  test('a source selected while stopped, and one in force before a stop, '
      'apply at the next start; the tempo stays', () async {
    expect(repository.setTempo(96), EngineResult.ok);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    repository.stopEngine();
    expect(repository.setClockSettings(_external), EngineResult.ok);
    for (var start = 0; start < 2; start++) {
      expect(repository.startEngine(_config), EngineResult.ok);
      expect(await repository.settleClockSettings(), EngineResult.ok);
      final snapshot = engine.snapshot();
      expect(snapshot.clockSync.state, le.ClockState.waiting);
      expect(snapshot.tempoBpm, 96);
      repository.stopEngine();
    }
    expect(repository.setClockSettings(const ClockSettings()), EngineResult.ok);
    expect(repository.startEngine(_config), EngineResult.ok);
    expect(await repository.settleClockSettings(), EngineResult.ok);
    expect(engine.snapshot().clockSync.state, le.ClockState.internal);
    expect(engine.snapshot().tempoBpm, 96);
  });

  test('a Session opened before the engine answered the source loads, and the '
      'source is selected after it', () async {
    await repository.settleClockSettings();
    callback.cancel();
    expect(repository.setClockSettings(_external), EngineResult.ok);
    final load = repository.applySession(rig());
    callback = Timer.periodic(
      const Duration(milliseconds: 1),
      (_) => engine.pump(frames: 0),
    );
    await load;
    expect(await repository.settleClockSettings(), EngineResult.ok);
    expect(repository.clockSettings, _external);
    expect(engine.snapshot().clockSync.applied.sourcePort, 2);
    expect(engine.snapshot().masterLengthFrames, _bar96);
    expect(engine.snapshot().tempoBpm, 96);
  });

  test('a tempo set while stopped applies at the start, also under a source '
      'the engine kept', () async {
    expect(repository.setTempo(120), EngineResult.ok);
    expect(await select(_external), EngineResult.ok);
    repository.stopEngine();
    expect(repository.setTempo(96), EngineResult.ok);
    expect(repository.startEngine(_config), EngineResult.ok);
    expect(await repository.settleClockSettings(), EngineResult.ok);
    expect(engine.snapshot().tempoBpm, 96);
    expect(engine.snapshot().clockSync.state, le.ClockState.waiting);
    repository.stopEngine();
    expect(repository.sessionTransport.tempoBpm, 96);
  });

  test('a source the engine could not answer is replaced by the next one, and '
      'applies once it runs again', () async {
    await repository.settleClockSettings();
    callback.cancel();
    expect(await select(_external), EngineResult.notReady);
    expect(repository.clockSettings, _external);
    const other = ClockSettings(sourcePort: 3);
    expect(await select(other), EngineResult.notReady);
    expect(repository.clockSettings, other);
    callback = Timer.periodic(
      const Duration(milliseconds: 1),
      (_) => engine.pump(frames: 0),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    ticks.add(null);
    expect(await repository.settleClockSettings(), EngineResult.ok);
    expect(engine.snapshot().clockSync.applied.sourcePort, 3);
  });
}
