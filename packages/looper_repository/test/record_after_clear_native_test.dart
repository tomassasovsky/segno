import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' show PumpedNativeEngine;

/// Record comes right behind a Clear, before the callback ran either: two MIDI
/// messages, or a pedal that does both.
void main() {
  group(LooperRepository, () {
    late PumpedNativeEngine engine;
    late LooperRepository repository;
    late StreamController<void> ticks;
    late List<int> refusals;

    setUp(() async {
      engine = PumpedNativeEngine();
      ticks = StreamController<void>.broadcast(sync: true);
      repository = LooperRepository(engine: engine, ticker: ticks.stream);
      refusals = [];
      repository.looperState.listen((_) {});
      repository.recordRefusals.listen(refusals.add);
      await Future<void>.delayed(Duration.zero);
      expect(
        repository.startEngine(
          const EngineConfig(
            inputChannels: 1,
            outputChannels: 2,
            maxLoopFrames: 48000,
          ),
        ),
        EngineResult.ok,
      );
      final driver = Timer.periodic(
        const Duration(milliseconds: 1),
        (_) => engine.pump(frames: 0),
      );
      await repository.settleRecordTimingSettings();
      await repository.settleRecordStartSettings();
      await repository.settleMixSettings();
      driver.cancel();
    });

    tearDown(() async {
      await repository.dispose();
      await ticks.close();
    });

    void block({double input = 0, int frames = 256}) {
      engine.pump(frames: frames, input: input);
      ticks.add(null);
    }

    void loop(int channel) {
      expect(repository.record(channel: channel), EngineResult.ok);
      block(input: .5);
      expect(repository.record(channel: channel), EngineResult.ok);
      block();
      block();
    }

    TrackState stateOf(int channel) => repository.state.tracks[channel].state;

    for (final tracks in [1, 2]) {
      for (final soundStart in [false, true]) {
        test('starts a take for a Record in the block of its Clear '
            '(loops: $tracks, sound start: $soundStart)', () async {
          for (var channel = 0; channel < tracks; channel++) {
            loop(channel);
          }
          if (soundStart) {
            expect(
              repository.setRecordStartSettings(
                countInBars: 0,
                soundStart: true,
                editKind: RecordStartEditKind.restore,
              ),
              EngineResult.ok,
            );
            block();
            block();
          }
          expect(repository.clear(), EngineResult.ok);
          final pressed = repository.record();
          expect(pressed.isOk || repository.recordRetryPending(0), isTrue);
          // The block of the Clear, and the poll that presses again.
          block(frames: 64);
          block(frames: 64, input: .5);
          expect(stateOf(0), TrackState.recording);
          expect(refusals, isEmpty);
        });
      }
    }

    test('starts no take when another Clear or an Undo follows the Record, '
        'all in one block', () {
      for (final last in [repository.clear, repository.undo]) {
        for (var channel = 0; channel < 2; channel++) {
          loop(channel);
        }
        expect(repository.clear(), EngineResult.ok);
        expect(repository.record(), EngineResult.notReady);
        last();
        expect(repository.recordRetryPending(0), isFalse);
        for (var i = 0; i < 4; i++) {
          block(input: .5);
        }
        expect(stateOf(0), isNot(TrackState.recording));
        expect(refusals, isEmpty);
        repository.clearAll([0, 1]);
        block();
        block();
      }
    });
  });
}
