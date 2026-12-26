import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;

import 'helpers/fake_audio_engine.dart';

/// The beats a stop at a track's end still has to wait (SEG-201).
void main() {
  late FakeAudioEngine engine;
  late LooperRepository repository;

  /// Two seconds of loop at 120 BPM: 4 beats at normal speed.
  void rig({
    int position = 0,
    double headRate = 1,
    bool reversed = false,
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
        positionFrames: position,
        headRate: headRate,
        reversed: reversed,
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

  test('counts what is left of the pass, and never says 0 on the way', () {
    rig(position: 36000);
    expect(repository.beatsToPassEnd(0), 3);
    rig(position: 95999);
    expect(repository.beatsToPassEnd(0), 1);
  });

  test('counts the speed and the direction', () {
    rig(position: 48000, headRate: 0.5);
    expect(repository.beatsToPassEnd(0), 4);
    rig(position: 24000, reversed: true);
    expect(repository.beatsToPassEnd(0), 1);
  });

  test("counts the loop's own beats, not the tempo's", () {
    // Recorded freely against 128 BPM, the loop holds 4 beats all the same.
    rig(position: 24000, bpm: 128, loopBeats: 4);
    expect(repository.beatsToPassEnd(0), 3);
    rig(position: 24000, bpm: 0, loopBeats: 4);
    expect(repository.beatsToPassEnd(0), 3);
  });

  test('is 0 with no tempo or no loop to count', () {
    rig(bpm: 0);
    expect(repository.beatsToPassEnd(0), 0);
    rig();
    expect(repository.beatsToPassEnd(1), 0);
  });
}
