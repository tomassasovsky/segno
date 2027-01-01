@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' show PumpedNativeEngine;
import 'package:segno_engine/segno_engine.dart' as le;

/// A saved Free or Song session opens on the actual native engine (SEG-108):
/// each track keeps its own length, and no shared loop is established.
void main() {
  late PumpedNativeEngine engine;
  late LooperRepository repository;
  late StreamController<void> ticks;
  late Timer callback;

  setUp(() {
    engine = PumpedNativeEngine();
    ticks = StreamController<void>.broadcast(sync: true);
    repository = LooperRepository(engine: engine, ticker: ticks.stream);
    expect(
      repository.startEngine(
        const EngineConfig(
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 1000,
        ),
      ),
      EngineResult.ok,
    );
    engine.pump(frames: 0);
    callback = Timer.periodic(
      const Duration(milliseconds: 1),
      (_) => engine.pump(frames: 0),
    );
  });
  tearDown(() async {
    callback.cancel();
    await repository.dispose();
    await ticks.close();
  });

  Float32List take(int frames, double level) =>
      Float32List.fromList(List.filled(frames, level));

  SessionRigLane lane(int index, Float32List pcm, {bool muted = false}) =>
      SessionRigLane(
        lane: index,
        layers: [RecordedSamples(pcm)],
        volume: 1,
        muted: muted,
        outputMask: 1,
        inputChannel: index,
      );

  // The shape of the console's "New session 5" (s-20261124-221825): two
  // sections of unrelated lengths, two lanes each, the second one's muted.
  SessionRig rig(LooperMode mode) => SessionRig(
    looperMode: mode,
    primaryTrack: 0,
    tracks: [
      SessionRigTrack(
        fadeAmount: 1,
        reversed: false,
        channel: 0,
        lanes: [lane(0, take(144, .25)), lane(1, take(144, .5))],
      ),
      SessionRigTrack(
        fadeAmount: 1,
        reversed: false,
        channel: 1,
        lanes: [
          lane(0, take(313, .5), muted: true),
          lane(1, take(313, .75), muted: true),
        ],
      ),
    ],
  );

  test('a session opens over one that had more lanes on its track '
      '(SEG-288)', () async {
    await repository.applySession(rig(LooperMode.free));
    expect(engine.snapshot().tracks[0].lanes, hasLength(2));

    // Longer, and with more Undo steps, than what the second lane held.
    final layers = [
      for (final level in [.1, .2, .3]) take(900, level),
    ];
    await repository.applySession(
      SessionRig(
        looperMode: LooperMode.free,
        primaryTrack: 0,
        tracks: [
          SessionRigTrack(
            fadeAmount: 1,
            reversed: false,
            channel: 0,
            lanes: [
              SessionRigLane(
                lane: 0,
                layers: [for (final pcm in layers) RecordedSamples(pcm)],
                volume: 1,
                muted: false,
                outputMask: 1,
                inputChannel: 0,
                history: const TrackHistory([
                  HistoryEntry(HistoryKind.layer),
                  HistoryEntry(HistoryKind.layer),
                ], undoCount: 2),
              ),
            ],
          ),
        ],
      ),
    );

    final track = engine.snapshot().tracks[0];
    expect(track.lanes, hasLength(1));
    expect((track.lengthFrames, track.undoDepth), (900, 2));
    expect([for (var o = 0; o < 3; o++) engine.exportLayer(0, 0, o)], layers);
  });

  test('a Song session that kept a recorded tempo pair from before a mode '
      'switch opens on its own clocks, not on that pair', () async {
    // The shape of the console's "t" (s-20261124-183112): recorded in Multi
    // at a derived tempo, then switched to Song and saved.
    await repository.applySession(
      SessionRig(
        looperMode: LooperMode.song,
        primaryTrack: 0,
        tempoBpm: 137.93,
        tempoSource: TempoSource.derived,
        recordedTempoBpm: 137.93,
        recordedLengthFrames: 453,
        tracks: [
          SessionRigTrack(
            fadeAmount: 1,
            reversed: false,
            channel: 0,
            lanes: [lane(0, take(453, .25))],
          ),
          SessionRigTrack(
            fadeAmount: 1,
            reversed: false,
            channel: 1,
            lanes: [lane(0, take(435, .5))],
          ),
        ],
      ),
    );

    final snapshot = engine.snapshot();
    expect(snapshot.masterLengthFrames, 0);
    expect(snapshot.tracks[0].state, le.TrackState.stopped);
    expect(snapshot.tracks[0].lengthFrames, 453);
    expect(snapshot.tracks[1].state, le.TrackState.stopped);
    expect(snapshot.tracks[1].lengthFrames, 435);
    expect(snapshot.tempoBpm, closeTo(137.93, 1e-3));
  });

  test('a session opens at its speed with each pitch kept under the bypass, '
      'and the next one at its own (#1179)', () async {
    SessionRig transformed({
      SpeedFactor speed = SpeedFactor.normal,
      int semitones = 0,
      bool bypass = false,
    }) => SessionRig(
      baseLengthFrames: 480,
      speed: speed,
      transposeBypass: bypass,
      tracks: [
        SessionRigTrack(
          fadeAmount: 1,
          reversed: false,
          channel: 0,
          transposeSemitones: semitones,
          lanes: [lane(0, take(480, .25))],
        ),
      ],
    );

    await repository.applySession(
      transformed(speed: SpeedFactor.half, semitones: -5, bypass: true),
    );
    var snapshot = engine.snapshot();
    expect(snapshot.speed, le.SpeedFactor.half);
    expect(snapshot.transposeBypass, isTrue);
    expect(snapshot.tracks[0].state, le.TrackState.stopped);
    expect(snapshot.tracks[0].transpose, (stored: -5, effective: 0));

    await repository.applySession(transformed());
    snapshot = engine.snapshot();
    expect(snapshot.speed, le.SpeedFactor.normal);
    expect(snapshot.transposeBypass, isFalse);
    expect(snapshot.tracks[0].transpose, (stored: 0, effective: 0));

    // A session without takes turns the last one's bypass off too.
    await repository.applySession(transformed(bypass: true));
    expect(engine.snapshot().transposeBypass, isTrue);
    await repository.applySession(const SessionRig());
    expect(engine.snapshot().transposeBypass, isFalse);
  });

  test('a session opens with its Quantize settings and bypass, and the next '
      'one with its own (SEG-306)', () async {
    SessionRig quantized({required bool bypass}) => SessionRig(
      baseLengthFrames: 480,
      defaultLoopQuantize: const LoopQuantize(
        LoopQuantizeNote.eighthTriplet,
        amount: 70,
      ),
      trackLoopQuantizeOverrides: const {1: LoopQuantize.off},
      loopQuantizeBypass: bypass,
      tracks: [
        SessionRigTrack(
          fadeAmount: 1,
          reversed: false,
          channel: 0,
          lanes: [lane(0, take(480, .25))],
        ),
      ],
    );

    await repository.applySession(quantized(bypass: true));
    var snapshot = engine.snapshot();
    expect(
      snapshot.loopQuantize,
      const le.LoopQuantize(le.LoopQuantizeNote.eighthTriplet, amount: 70),
    );
    expect(snapshot.tracks[0].loopQuantizeOverride, isNull);
    expect(snapshot.tracks[1].loopQuantizeOverride, le.LoopQuantize.off);
    expect(snapshot.loopQuantizeBypass, isTrue);

    await repository.applySession(quantized(bypass: false));
    expect(engine.snapshot().loopQuantizeBypass, isFalse);

    // A session without takes turns the last one's bypass off too.
    await repository.applySession(quantized(bypass: true));
    await repository.applySession(const SessionRig());
    snapshot = engine.snapshot();
    expect(snapshot.loopQuantizeBypass, isFalse);
    expect(snapshot.loopQuantize, le.LoopQuantize.off);
    expect(snapshot.tracks[1].loopQuantizeOverride, isNull);
  });

  for (final mode in [LooperMode.song, LooperMode.free]) {
    test('a ${mode.name} session with two tracks of different lengths opens '
        'with each track stopped on its own length', () async {
      await repository.applySession(rig(mode));

      final snapshot = engine.snapshot();
      expect(snapshot.masterLengthFrames, 0);
      expect(snapshot.tracks[0].state, le.TrackState.stopped);
      expect(snapshot.tracks[0].lengthFrames, 144);
      expect(snapshot.tracks[1].state, le.TrackState.stopped);
      expect(snapshot.tracks[1].lengthFrames, 313);
      expect(engine.exportTrackLane(1, 1), take(313, .75));
      expect(repository.sessionTransport.looperMode, mode);

      // The opened take plays on its own clock: it laps at its own length.
      expect(engine.play(), le.EngineResult.ok);
      engine
        ..pump(frames: 0)
        ..pump(frames: 200);
      final playing = engine.snapshot();
      expect(playing.masterLengthFrames, 0);
      expect(playing.tracks[0].state, le.TrackState.playing);
      // The 200th frame played sits at index 199 of the take, once lapped.
      expect(playing.tracks[0].positionFrames, 199 - 144);
    });
  }
}
