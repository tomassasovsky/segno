@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' show PumpedNativeEngine;
import 'package:segno_engine/segno_engine.dart' as le;

/// The clear a blocked looper mode asks for, and its Undo, on the actual
/// native engine (SEG-195).
void main() {
  test('a cleared timing track that no longer fits Sync comes back with Undo '
      'in Free', () async {
    final engine = PumpedNativeEngine();
    final ticks = StreamController<void>.broadcast(sync: true);
    final repository = LooperRepository(engine: engine, ticker: ticks.stream);
    final subscription = repository.looperState.listen((_) {});
    addTearDown(() async {
      await subscription.cancel();
      await repository.dispose();
      await ticks.close();
    });
    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        engine.pump(frames: 256);
        ticks.add(null);
        await Future<void>.delayed(Duration.zero);
      }
    }

    Future<void> switchTo(LooperMode mode) async {
      expect(repository.setLooperMode(mode), EngineResult.ok);
      await settle();
      expect(repository.state.transport.looperMode, mode);
    }

    List<int> lengths() => [
      for (final track in engine.snapshot().tracks.take(3)) track.lengthFrames,
    ];

    expect(
      repository.startEngine(
        const EngineConfig(
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 4000,
        ),
      ),
      EngineResult.ok,
    );
    await settle();
    await switchTo(LooperMode.sync);
    // The timing track is a quarter of the other two, which Sync takes.
    for (final (channel, frames) in [(0, 256), (1, 1024), (2, 1024)]) {
      expect(
        engine.importTrack(
          channel,
          Float32List.fromList(List.filled(frames, .5)),
        ),
        le.EngineResult.ok,
      );
    }
    expect(engine.commitSession(256, loopBeats: 0), le.EngineResult.ok);
    await settle();
    expect(lengths(), [256, 1024, 1024]);

    expect(
      repository.clearLooperModeBlock(LooperMode.multi),
      const LooperModeBlock(LooperModeGate.spans, channels: [0]),
    );
    await settle();
    await switchTo(LooperMode.multi);

    // Track 2 keeps the time now, and a quarter of it does not fit back.
    await switchTo(LooperMode.sync);
    expect(repository.undo(), EngineResult.modeMismatch);

    await switchTo(LooperMode.free);
    expect(repository.undo(), EngineResult.ok);
    await settle();
    expect(lengths(), [256, 1024, 1024]);
  });

  // SEG-209: one bar at 120 BPM and one at 90 play together, so no mode with
  // a shared loop asks for a track to be cleared.
  test(
    'loops of one length from two tempos do not block Sync or Band',
    () async {
      final engine = PumpedNativeEngine();
      final ticks = StreamController<void>.broadcast(sync: true);
      final repository = LooperRepository(engine: engine, ticker: ticks.stream);
      final subscription = repository.looperState.listen((_) {});
      addTearDown(() async {
        await subscription.cancel();
        await repository.dispose();
        await ticks.close();
      });
      Future<void> settle() async {
        for (var i = 0; i < 20; i++) {
          engine.pump(frames: 256);
          ticks.add(null);
          await Future<void>.delayed(Duration.zero);
        }
      }

      expect(
        repository.startEngine(
          const EngineConfig(
            sampleRate: 4000,
            inputChannels: 1,
            outputChannels: 1,
            maxLoopFrames: 40000,
          ),
        ),
        EngineResult.ok,
      );
      await settle();
      expect(engine.setFollowTempo(follow: true).result, le.EngineResult.ok);
      expect(repository.setTempo(120), EngineResult.ok);
      await settle();
      expect(
        engine.importTrack(0, Float32List.fromList(List.filled(8000, .5))),
        le.EngineResult.ok,
      );
      expect(engine.commitSession(8000, loopBeats: 4), le.EngineResult.ok);
      expect(engine.play(), le.EngineResult.ok);
      await settle();
      expect(repository.setTempo(90), EngineResult.ok);
      await settle();
      expect(engine.record(channel: 1), le.EngineResult.ok);
      engine.pump(frames: 10000);
      expect(engine.record(channel: 1), le.EngineResult.ok);
      await settle();
      await settle();
      await settle();
      expect(
        [for (final t in engine.snapshot().tracks.take(2)) t.lengthFrames],
        [8000, 10667],
      );

      for (final mode in [LooperMode.sync, LooperMode.band, LooperMode.multi]) {
        expect(
          repository.looperModeBlock(mode).gate,
          isNot(LooperModeGate.spans),
        );
        expect(repository.setLooperMode(mode), EngineResult.ok);
        await settle();
        expect(repository.state.transport.looperMode, mode);
        expect(repository.state.transport.tempoBpm, 90);
      }
    },
  );
}
