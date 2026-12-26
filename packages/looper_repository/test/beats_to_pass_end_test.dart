import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;

import 'helpers/fake_audio_engine.dart';

/// The beats a stop at a pass's end still has to wait (SEG-201).
void main() {
  late FakeAudioEngine engine;
  late LooperRepository repository;

  /// Two seconds of loop at 120 BPM hold 4 beats.
  void rig({
    int left = 96000,
    le.TrackWait? wait = le.TrackWait.end,
    double bpm = 120,
    int loopBeats = 0,
  }) => engine.nextSnapshot = engine.nextSnapshot.copyWith(
    sampleRate: 48000,
    tempoBpm: bpm,
    masterLengthFrames: 96000,
    loopBeats: loopBeats,
    tracks: [
      le.TrackSnapshot(
        state: le.TrackState.playing,
        volume: 1,
        muted: false,
        lengthFrames: 96000,
        undoDepth: 0,
        rms: 0,
        peak: 0,
        wait: wait,
        waitFrames: left,
      ),
      const le.TrackSnapshot.empty(),
    ],
  );

  setUp(() {
    engine = FakeAudioEngine();
    final ticks = StreamController<void>.broadcast();
    addTearDown(ticks.close);
    repository = LooperRepository(engine: engine, ticker: ticks.stream);
    addTearDown(repository.dispose);
  });

  test('counts what the engine says is left, and never 0 on the way', () {
    rig(left: 72000);
    expect(repository.beatsToPassEnd(0), 3);
    rig(left: 60000);
    expect(repository.beatsToPassEnd(0), 3);
    rig(left: 1);
    expect(repository.beatsToPassEnd(0), 1);
  });

  test("counts the loop's own beats, not the tempo's", () {
    // Recorded freely against 128 BPM, the loop holds 4 beats all the same.
    rig(left: 72000, bpm: 128, loopBeats: 4);
    expect(repository.beatsToPassEnd(0), 3);
    rig(left: 72000, bpm: 0, loopBeats: 4);
    expect(repository.beatsToPassEnd(0), 3);
  });

  test('is 0 with no tempo to count on or no such stop', () {
    rig(bpm: 0);
    expect(repository.beatsToPassEnd(0), 0);
    rig(wait: null);
    expect(repository.beatsToPassEnd(0), 0);
    expect(repository.beatsToPassEnd(1), 0);
    expect(repository.beatsToPassEnd(9), 0);
  });
}
