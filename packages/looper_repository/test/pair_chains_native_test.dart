@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' show PumpedNativeEngine;

/// The effects of a linked pair on the native engine (SEG-256): both inputs
/// sound through them, live and in the take.
void main() {
  test('both inputs of a pair are heard and recorded through its effects, and '
      'the take keeps its sound once they are unlinked', () async {
    final engine = PumpedNativeEngine();
    final ticks = StreamController<void>.broadcast(sync: true);
    final repo = LooperRepository(engine: engine, ticker: ticks.stream);
    addTearDown(repo.dispose);
    addTearDown(ticks.close);
    addTearDown(repo.looperState.listen((_) {}).cancel);
    expect(
      repo.startEngine(
        const EngineConfig(
          inputChannels: 2,
          outputChannels: 2,
          maxLoopFrames: 48000,
        ),
      ),
      EngineResult.ok,
    );
    Future<void> settle() async {
      for (var i = 0; i < 40; i++) {
        engine.pump(frames: 0);
        await Future<void>.delayed(const Duration(milliseconds: 1));
        ticks.add(null);
      }
    }

    // One block with both inputs at the same level.
    Float32List played({double input = 0}) {
      final block = Float32List(4096 * 2);
      engine.pump(frames: 4096, input: input, output: block);
      return block;
    }

    // The same, as (left, right) peaks.
    (double, double) heard({double input = 0}) {
      final block = played(input: input);
      var (left, right) = (0.0, 0.0);
      for (var i = 0; i < block.length; i += 2) {
        if (block[i].abs() > left) left = block[i].abs();
        if (block[i + 1].abs() > right) right = block[i + 1].abs();
      }
      return (left, right);
    }

    await settle();
    for (final input in [0, 1]) {
      repo.setMonitorInputMode(input: input, mode: MonitorMode.on);
    }
    expect(repo.setInputPair(input: 0, paired: true), EngineResult.ok);
    await settle();
    final (dry, dryRight) = heard(input: 0.2);
    expect(dry, greaterThan(0));
    expect(dryRight, dry);

    repo.setMonitorEffects(
      input: 0,
      effects: [
        BuiltInEffect(
          type: TrackEffectType.overdrive,
          placement: FxPlacement.pre,
        ),
      ],
    );
    await settle();
    heard(input: 0.2);
    final (wet, wetRight) = heard(input: 0.2);
    expect(wet, isNot(closeTo(dry, 0.01)));
    expect(wetRight, wet);

    for (final input in [0, 1]) {
      repo.setMonitorInputMode(input: input, mode: MonitorMode.off);
    }
    repo.setLaneCount(channel: 0, count: 2);
    for (final lane in [0, 1]) {
      repo.setLaneInput(channel: 0, lane: lane, inputChannel: lane);
    }
    await settle();
    expect(repo.record(), EngineResult.ok);
    heard(input: 0.2);
    expect(repo.record(), EngineResult.ok);
    await settle();
    // The loop is one block long. Its effects run live, the same every pass,
    // until the background render of them is in: that starts a pass
    // differently, so wait for the change.
    played();
    final live = played();
    expect(played(), live);
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    var rendered = false;
    while (!rendered && DateTime.now().isBefore(deadline)) {
      await settle();
      rendered = played().indexed.any((each) => each.$2 != live[each.$1]);
    }
    expect(rendered, isTrue);
    // The rest of the change to the render.
    played();
    final take = played();
    expect(played(), take);
    expect(take.any((sample) => sample.abs() > 0.01), isTrue);
    for (var i = 0; i < take.length; i += 2) {
      expect(take[i + 1], take[i]);
    }

    expect(repo.setInputPair(input: 0, paired: false), EngineResult.ok);
    await settle();
    expect(played(), take);
  });
}
