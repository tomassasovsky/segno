import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/segno_engine.dart' show TrackSnapshot;

import 'helpers/fake_audio_engine.dart';

TrackSnapshot _playing(
  TransposePitch transpose, {
  le.TrackState state = le.TrackState.playing,
}) => TrackSnapshot(
  state: state,
  volume: 1,
  muted: false,
  lengthFrames: 48000,
  undoDepth: 0,
  rms: 0,
  peak: 0,
  transpose: transpose,
);

void main() {
  group('LooperRepository Transpose (#1179)', () {
    late FakeAudioEngine engine;
    late LooperRepository repository;
    late StreamController<void> ticks;

    setUp(() {
      engine = FakeAudioEngine();
      ticks = StreamController<void>.broadcast(sync: true);
      repository = LooperRepository(engine: engine, ticker: ticks.stream)
        ..startEngine(const EngineConfig());
    });
    tearDown(() async {
      await repository.dispose();
      await ticks.close();
    });

    test(
      'a step completes with the callback receipt, the limit included',
      () async {
        expect(
          await repository.transposeTrack(channel: 2, delta: -1),
          EngineResult.ok,
        );
        expect(engine.lastTransposeStep, (channel: 2, delta: -1));
        engine.transposeResult = le.EngineResult.capacity; // at +-12
        expect(
          await repository.transposeTrack(channel: 2, delta: 1),
          EngineResult.capacity,
        );
        expect(engine.lastTransposeStep, (channel: 2, delta: 1));
      },
    );

    test(
      'install and bypass post their arguments and await receipts',
      () async {
        expect(
          await repository.installTranspose(channel: 1, semitones: -7),
          EngineResult.ok,
        );
        expect(engine.lastTransposeInstall, (channel: 1, semitones: -7));
        engine.transposeResult = le.EngineResult.notReady;
        expect(
          await repository.setTransposeBypass(bypassed: true),
          EngineResult.notReady,
        );
        expect(engine.lastTransposeBypass, isTrue);
      },
    );

    test('a track whose render the engine gave up on reads refused, and the '
        'engine is asked only while a pitch waits', () async {
      final states = <LooperState>[];
      final subscription = repository.looperState.listen(states.add);
      await Future<void>.delayed(Duration.zero);
      engine
        ..seededTransposeCacheStates[0] = le.LaneCacheState.gaveUp
        ..seededTransposeCacheStates[1] = le.LaneCacheState.rendering
        ..seededTransposeCacheStates[2] = le.LaneCacheState.gaveUp
        ..nextSnapshot = engine.nextSnapshot.copyWith(
          tracks: [
            _playing((stored: 2, effective: 0)),
            _playing((stored: 2, effective: 0)),
            _playing((stored: 2, effective: 2)),
          ],
        );
      ticks.add(null);
      expect(
        [for (final track in repository.state.tracks) track.transposeRefused],
        [true, false, false],
      );
      engine.nextSnapshot = engine.nextSnapshot.copyWith(transposeBypass: true);
      ticks.add(null);
      expect(repository.state.tracks.first.transposeRefused, isFalse);
      await subscription.cancel();
    });

    test('a punch-in refused as transformed at 1x is reported as the '
        "track's Transpose", () async {
      final transposed = <int>[];
      final speed = <int>[];
      final subscriptions = [
        repository.transposeRecordRefusals.listen(transposed.add),
        repository.speedRecordRefusals.listen(speed.add),
      ];
      engine
        ..recordResult = le.EngineResult.transformed
        ..nextSnapshot = engine.nextSnapshot.copyWith(
          tracks: [_playing((stored: 2, effective: 2))],
        );
      expect(repository.record(), EngineResult.transformed);
      await Future<void>.delayed(Duration.zero);
      expect(transposed, [0]);
      // The same refusal of a track at its recorded pitch is a take a tempo
      // change moved, and of a bypassed one too: not Transpose's to explain.
      engine.nextSnapshot = engine.nextSnapshot.copyWith(transposeBypass: true);
      repository.record();
      engine.nextSnapshot = engine.nextSnapshot.copyWith(
        transposeBypass: false,
        tracks: [_playing((stored: 0, effective: 0))],
      );
      repository.record();
      await Future<void>.delayed(Duration.zero);
      expect(transposed, [0]);
      expect(speed, isEmpty);
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    });

    test('Record plays a stopped transposed track, which takes no '
        'overdub', () async {
      final transposed = <int>[];
      final subscription = repository.transposeRecordRefusals.listen(
        transposed.add,
      );
      engine
        ..recordResult = le.EngineResult.transformed
        ..nextSnapshot = engine.nextSnapshot.copyWith(
          tracks: [
            _playing((stored: 2, effective: 2), state: le.TrackState.stopped),
          ],
        );
      expect(repository.record(), EngineResult.ok);
      await Future<void>.delayed(Duration.zero);
      expect(engine.calls, contains('play'));
      expect(transposed, isEmpty);
      await subscription.cancel();
    });

    test('an admission refusal completes at once and posts nothing', () async {
      engine.transposeAdmission =
          le.EngineResult.invalid; // e.g. an empty track
      expect(
        await repository.transposeTrack(channel: 0, delta: 1),
        EngineResult.invalid,
      );
      expect(
        await repository.installTranspose(channel: 0, semitones: 2),
        EngineResult.invalid,
      );
      expect(
        await repository.setTransposeBypass(bypassed: false),
        EngineResult.invalid,
      );
      expect(engine.lastTransposeStep, isNull);
      expect(engine.lastTransposeInstall, isNull);
      expect(engine.lastTransposeBypass, isNull);
    });

    test('projects stored and sounding pitches and the bypass', () async {
      // What the stream published, so a change the dedupe swallows fails.
      LooperState? published;
      final subscription = repository.looperState.listen((s) => published = s);
      addTearDown(subscription.cancel);
      Future<LooperState> tick() async {
        ticks.add(null);
        await Future<void>.delayed(Duration.zero);
        return published!;
      }

      expect(repository.state.tracks[0].transpose, (stored: 0, effective: 0));
      expect(repository.state.transposeBypass, isFalse);
      // The bypass alone is a change worth publishing, even with no track
      // transposed.
      engine.nextSnapshot = engine.nextSnapshot.copyWith(transposeBypass: true);
      expect((await tick()).transposeBypass, isTrue);
      engine.nextSnapshot = engine.nextSnapshot.copyWith(
        transposeBypass: false,
      );
      expect((await tick()).transposeBypass, isFalse);
      // Stored but pending: the face must not claim the pitch yet.
      engine.nextSnapshot = engine.nextSnapshot.copyWith(
        tracks: [
          _playing((stored: 5, effective: 0)),
          ...engine.nextSnapshot.tracks.skip(1),
        ],
      );
      expect((await tick()).tracks[0].transpose, (stored: 5, effective: 0));
      engine.nextSnapshot = engine.nextSnapshot.copyWith(
        tracks: [
          _playing((stored: 5, effective: 5)),
          ...engine.nextSnapshot.tracks.skip(1),
        ],
      );
      expect((await tick()).tracks[0].transpose, (stored: 5, effective: 5));
      engine.nextSnapshot = engine.nextSnapshot.copyWith(
        transposeBypass: true,
        tracks: [
          _playing((stored: 5, effective: 0)),
          ...engine.nextSnapshot.tracks.skip(1),
        ],
      );
      expect((await tick()).transposeBypass, isTrue);
      expect(published!.tracks[0].transpose, (stored: 5, effective: 0));
    });
  });
}
