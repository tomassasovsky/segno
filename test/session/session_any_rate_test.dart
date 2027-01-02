import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/session/session_mapping.dart';
import 'package:segno_engine/segno_engine.dart' show PumpedNativeEngine;
import 'package:session_repository/session_repository.dart';

/// One console, on the real engine, whose device runs at [rate].
class _Console {
  new(this.rate, this.root) {
    expect(
      looper.startEngine(
        EngineConfig(
          sampleRate: rate,
          inputChannels: 1,
          outputChannels: 2,
          maxLoopFrames: rate * 20,
        ),
      ),
      EngineResult.ok,
    );
    engine.pump(frames: 0);
    _callback = Timer.periodic(
      const Duration(milliseconds: 1),
      (_) => engine.pump(frames: 0),
    );
    addTearDown(close);
  }

  final int rate;
  final Directory root;
  final engine = PumpedNativeEngine();
  late final looper = LooperRepository(engine: engine);
  late final sessions = SessionRepository(
    guards: GuardRegistry(),
    engine: engine,
    sessionsRoot: () async => root.path,
    syncDirectory: (_) {},
  );
  late final Timer _callback;
  bool _closed = false;

  Future<void> apply(SessionRig rig) => looper.applySession(
    rig,
    clearPollInterval: const Duration(milliseconds: 1),
  );

  Future<Session> open(String name) async {
    final opened = await sessions.open('${root.path}/$name');
    await apply(rigFromBundle(opened.bundle));
    return opened.bundle.session;
  }

  Future<Session> save(String name) =>
      sessions.save('${root.path}/$name', settings: const SessionSettings());

  /// What [frames] frames of the left output hold.
  Float32List play(int frames) {
    final out = Float32List(frames * 2);
    engine.pump(frames: frames, output: out);
    return Float32List.fromList([for (var f = 0; f < frames; f++) out[2 * f]]);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _callback.cancel();
    await looper.dispose();
  }
}

/// A session saved at one rate opens on a device that runs at any other
/// (SEG-288), through the real engine.
void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('segno-any-rate-'));
  tearDown(() => root.deleteSync(recursive: true));

  final random = math.Random(288);
  Float32List noise(int samples) => Float32List.fromList([
    for (var i = 0; i < samples; i++) random.nextDouble() / 2 - .25,
  ]);

  SessionRigTrack track(
    int channel,
    int frames, {
    int lanes = 1,
    int steps = 0,
    bool heard = false,
    int span = 0,
    int transpose = 0,
    Float32List? samples,
  }) {
    final history = TrackHistory([
      for (var i = 0; i < steps; i++) const HistoryEntry(HistoryKind.layer),
    ], undoCount: steps);
    return SessionRigTrack(
      channel: channel,
      fadeAmount: 1,
      reversed: false,
      spanFrames: span,
      transposeSemitones: transpose,
      lanes: [
        for (var lane = 0; lane < lanes; lane++)
          SessionRigLane(
            lane: lane,
            layers: [
              for (var i = 0; i <= steps; i++)
                RecordedSamples(samples ?? noise(frames)),
            ],
            heard: [
              if (heard)
                for (var i = 0; i <= steps; i++)
                  RecordedSamples(noise(frames * 2), channels: 2),
            ],
            volume: 1,
            muted: false,
            outputMask: 3,
            inputChannel: 0,
            history: history,
          ),
      ],
    );
  }

  Map<String, List<int>> audioOf(String name) => {
    for (final file in Directory(
      '${root.path}/$name/${SessionRepository.audioFolder}',
    ).listSync().cast<File>())
      file.uri.pathSegments.last: file.readAsBytesSync(),
  };

  final rigs = {
    'Sync, with a half track, steps, lanes and heard takes': SessionRig(
      looperMode: LooperMode.sync,
      baseLengthFrames: 10002,
      tracks: [
        track(0, 10002, steps: 2, heard: true),
        track(1, 5001, lanes: 2),
        track(2, 20004, transpose: 3),
        track(3, 40008),
      ],
    ),
    'Multi, of an odd length': SessionRig(
      baseLengthFrames: 10001,
      tracks: [track(0, 10001, steps: 1), track(5, 10001)],
    ),
    'Free': SessionRig(
      looperMode: LooperMode.free,
      tracks: [track(0, 10001), track(1, 7003, steps: 1)],
    ),
    // Two beats at 120 bpm, then at 97.
    'after a tempo change': SessionRig(
      looperMode: LooperMode.sync,
      tempoBpm: 97,
      tempoSource: TempoSource.manual,
      loopBeats: 2,
      baseLengthFrames: (2 * 60 / 97 * 44100).round(),
      recordedTempoBpm: 120,
      recordedLengthFrames: 44100,
      tracks: [
        track(0, 44100, steps: 1),
        track(1, 22050),
        track(
          2,
          (2 * 60 / 97 * 44100).round(),
          span: (2 * 60 / 97 * 44100).round(),
        ),
      ],
    ),
  };

  for (final MapEntry(key: name, value: rig) in rigs.entries) {
    for (final rate in [48000, 96000]) {
      test('$name: from 44.1 kHz to ${rate ~/ 1000} kHz and back', () async {
        final first = _Console(44100, root);
        await first.apply(rig);
        final saved = await first.save('first');
        await first.close();

        final there = _Console(rate, root);
        final opened = await there.open('first');
        final tracks = there.engine.snapshot().tracks;
        for (final was in saved.tracks) {
          final now = tracks[was.channel];
          expect(now.state.name, 'stopped');
          expect(
            now.lengthFrames / rate,
            closeTo(was.lengthFrames / 44100, 2.5 / 44100),
          );
          expect(now.undoDepth, was.lanes.first.history.undoCount);
        }
        expect(there.engine.snapshot().tempoBpm, closeTo(saved.tempoBpm, .01));
        final savedThere = await there.save('there');
        await there.close();

        expect(opened.sampleRate, rate);
        expect(savedThere.sampleRate, rate);
        expect(
          audioOf('there').values,
          unorderedEquals(audioOf('first').values),
        );

        final back = _Console(44100, root);
        await back.open('there');
        final again = await back.save('again');

        expect(again.recordedLengthFrames, saved.recordedLengthFrames);
        expect(again.tracks, saved.tracks);
        expect(
          again.baseLengthFrames,
          closeTo(
            saved.baseLengthFrames,
            saved.recordedLengthFrames > 0 ? 1 : 0,
          ),
        );
        expect(audioOf('again'), audioOf('first'));
      });
    }
  }

  test('an overdub made at another rate leaves the loop it went over as it '
      'was recorded', () async {
    final first = _Console(44100, root);
    await first.apply(
      SessionRig(baseLengthFrames: 10001, tracks: [track(0, 10001)]),
    );
    final saved = await first.save('first');
    await first.close();

    final there = _Console(96000, root);
    await there.open('first');
    expect(there.looper.play(), EngineResult.ok);
    there.engine.pump(frames: 30000);
    expect(there.looper.record(), EngineResult.ok);
    there.engine.pump(frames: 10000, input: .1);
    expect(there.looper.record(), EngineResult.ok);
    there.engine.pump(frames: 30000);
    final savedThere = await there.save('there');
    await there.close();

    final [was, over] = savedThere.tracks.single.lanes.single.layers;
    expect((was.identity!.sampleRate, was.identity!.frames), (44100, 10001));
    expect(over.identity!.sampleRate, 96000);
    expect(over.lengthFrames, isNull);

    final back = _Console(44100, root);
    await back.open('there');
    expect(back.engine.snapshot().tracks[0].lengthFrames, 10001);
    final again = await back.save('again');
    final [step, loop] = again.tracks.single.lanes.single.layers;
    expect(step, saved.tracks.single.lanes.single.layers.single);
    expect(loop.identity, over.identity);
    expect(loop.lengthFrames, 10001);
  });

  for (final rate in [48000, 88200, 96000]) {
    test('a loop of an odd length that was halved goes back to its length at '
        '$rate Hz', () async {
      // Four beats at 120 bpm, a frame short.
      final first = _Console(44100, root);
      await first.apply(
        SessionRig(
          tempoBpm: 120,
          tempoSource: TempoSource.manual,
          loopBeats: 4,
          baseLengthFrames: 88199,
          tracks: [track(0, 88199)],
        ),
      );
      expect(
        await first.looper.editLength(channel: 0, edit: LengthEdit.firstHalf),
        EngineResult.ok,
      );
      await first.save('first');
      await first.close();

      final there = _Console(rate, root);
      await there.open('first');
      final half = there.engine.snapshot().tracks[0].lengthFrames;
      expect(half, rate);
      expect(there.looper.undo(), EngineResult.ok);
      there.engine.pump(frames: 0);
      expect(there.engine.snapshot().tracks[0].lengthFrames, half * 2 - 1);
    });

    test('a loop of an odd length that was halved, doubled and undone is '
        'redone at $rate Hz', () async {
      final first = _Console(44100, root);
      await first.apply(
        SessionRig(
          tempoBpm: 120,
          tempoSource: TempoSource.manual,
          loopBeats: 4,
          baseLengthFrames: 88195,
          tracks: [track(0, 88195)],
        ),
      );
      for (final edit in [LengthEdit.firstHalf, LengthEdit.doubled]) {
        expect(
          await first.looper.editLength(channel: 0, edit: edit),
          EngineResult.ok,
        );
      }
      for (var n = 0; n < 2; n++) {
        expect(first.looper.undo(), EngineResult.ok);
        first.engine.pump(frames: 0);
      }
      await first.save('first');
      await first.close();

      final there = _Console(rate, root);
      await there.open('first');
      int length() => there.engine.snapshot().tracks[0].lengthFrames;
      final loop = length();
      for (final redone in [(loop + 1) ~/ 2, (loop + 1) ~/ 2 * 2]) {
        expect(there.looper.redo(), EngineResult.ok);
        there.engine.pump(frames: 0);
        expect(length(), redone);
      }
    });
  }

  test('it sounds at the pitch and the time it was recorded at', () async {
    // 20 turns of a sine in a tenth of a second.
    double at(double seconds) => .2 * math.sin(2 * math.pi * 200 * seconds);
    final first = _Console(44100, root);
    await first.apply(
      SessionRig(
        baseLengthFrames: 4410,
        tracks: [
          track(
            0,
            4410,
            samples: Float32List.fromList([
              for (var f = 0; f < 4410; f++) at(f / 44100),
            ]),
          ),
        ],
      ),
    );
    await first.save('first');
    await first.close();

    final there = _Console(96000, root);
    await there.open('first');
    expect(there.looper.play(), EngineResult.ok);
    // Past the fade in, then two laps across the loop point.
    there.play(9600 * 2);
    final heard = there.play(9600 * 2);

    var most = 0.0;
    for (final (f, sample) in heard.indexed) {
      most = math.max(most, (sample - at(f / 96000)).abs());
    }
    expect(most, lessThan(.001));
  });
}
