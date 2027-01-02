import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart'
    show EngineSnapshot, LaneSnapshot, TrackSnapshot;
import 'package:segno_engine/segno_engine.dart'
    as le
    show EngineResult, LatencyState, TrackState;

import 'helpers/fake_audio_engine.dart';

/// A fixed-eight-track rig with [count] tracks in the authored state.
EngineSnapshot _rig(
  int count, {
  le.TrackState state = le.TrackState.empty,
  int framesProcessed = 0,
  bool countInCancelGrace = false,
}) => EngineSnapshot(
  isRunning: true,
  devicePresent: true,
  sampleRate: 48000,
  bufferFrames: 128,
  inputChannels: 2,
  outputChannels: 2,
  framesProcessed: framesProcessed,
  xrunCount: 0,
  inputRms: 0,
  inputPeak: 0,
  outputRms: 0,
  latencyState: le.LatencyState.idle,
  measuredLatencyMs: -1,
  tracks: [
    for (var i = 0; i < count; i++)
      TrackSnapshot(
        state: state,
        countInCancelGrace: countInCancelGrace,
        volume: 1,
        muted: false,
        lengthFrames: state == le.TrackState.empty ? 0 : 48000,
        undoDepth: 0,
        rms: 0,
        peak: 0,
        lanes: const [
          LaneSnapshot(
            inputChannel: 0,
            outputMask: 3,
            volume: 1,
            muted: false,
            lengthFrames: 0,
            rms: 0,
            peak: 0,
          ),
        ],
      ),
    for (var i = count; i < 8; i++) const TrackSnapshot.empty(),
  ],
);

/// #1146: a fresh capture the engine refuses with notReady sits in the
/// one-block window after an Undo-to-empty, Clear or cancelled take. The
/// repository owes the press exactly one retry after a further callback block
/// has published; a second refusal is reported instead of dropped.
void main() {
  late FakeAudioEngine engine;
  late StreamController<void> ticker;
  late List<int> refusals;

  setUp(() {
    engine = FakeAudioEngine();
    ticker = StreamController<void>.broadcast();
    engine.nextSnapshot = _rig(2);
    refusals = [];
  });

  tearDown(() => ticker.close());

  LooperRepository start() {
    final repo = LooperRepository(engine: engine, ticker: ticker.stream)
      ..startEngine(const EngineConfig());
    addTearDown(repo.dispose);
    final states = repo.looperState.listen((_) {});
    addTearDown(states.cancel);
    final reported = repo.recordRefusals.listen(refusals.add);
    addTearDown(reported.cancel);
    return repo;
  }

  int recordCalls() => engine.calls.where((call) => call == 'record').length;

  Future<void> poll() async {
    ticker.add(null);
    await Future<void>.delayed(Duration.zero);
  }

  group('a fresh capture the engine refused', () {
    test(
      'is retried once after the next published block and lands quietly',
      () async {
        final repo = start();
        engine.recordResult = le.EngineResult.notReady;

        expect(repo.record(), EngineResult.notReady);
        expect(recordCalls(), 1);
        expect(repo.recordRetryPending(0), isTrue);

        // The emptying has not published (the ring is unsettled): the retry
        // waits.
        engine.commandsAreSettled = false;
        await poll();
        expect(recordCalls(), 1);
        expect(repo.recordRetryPending(0), isTrue);

        // Everything posted before the press has published: the one retry
        // lands.
        engine
          ..recordResult = le.EngineResult.ok
          ..commandsAreSettled = true
          ..nextSnapshot = _rig(2, framesProcessed: 128);
        await poll();
        expect(recordCalls(), 2);
        expect(repo.recordRetryPending(0), isFalse);
        expect(engine.imageRevisions.keys, [0], reason: 'the capture started');
        expect(refusals, isEmpty);

        await poll();
        expect(recordCalls(), 2, reason: 'exactly one retry');
      },
    );

    test(
      'refused twice reports the lost press and starts no capture',
      () async {
        final repo = start();
        engine.recordResult = le.EngineResult.notReady;

        expect(repo.record(), EngineResult.notReady);
        engine.nextSnapshot = _rig(2, framesProcessed: 128);
        await poll();

        expect(recordCalls(), 2);
        expect(refusals, [0]);
        expect(repo.recordRetryPending(0), isFalse);
        expect(engine.imageRevisions, isEmpty);

        await poll();
        expect(recordCalls(), 2, reason: 'no third attempt');
        expect(refusals, [0]);
      },
    );

    test('with the memory full says so once and is not tried again', () async {
      final repo = start();
      final full = <int>[];
      final reported = repo.memoryRefusals.listen(full.add);
      addTearDown(reported.cancel);
      final before = repo.refusalNotices;
      engine.recordResult = le.EngineResult.capacity;

      expect(repo.record(), EngineResult.capacity);
      expect(repo.refusalNotices, before + 1);
      expect(repo.recordRetryPending(0), isFalse);
      await poll();
      expect(recordCalls(), 1);
      expect(full, [0]);
      expect(refusals, isEmpty);
    });

    test('whose retry finds the memory full says that and no more', () async {
      final repo = start();
      final full = <int>[];
      final reported = repo.memoryRefusals.listen(full.add);
      addTearDown(reported.cancel);
      engine.recordResult = le.EngineResult.notReady;

      expect(repo.record(), EngineResult.notReady);
      engine
        ..recordResult = le.EngineResult.capacity
        ..nextSnapshot = _rig(2, framesProcessed: 128);
      await poll();
      expect(recordCalls(), 2);
      expect(full, [0]);
      expect(refusals, isEmpty);
    });

    test(
      'waits a bounded number of polls for publication, then retries',
      () async {
        final repo = start();
        engine
          ..recordResult = le.EngineResult.notReady
          ..commandsAreSettled = false;

        expect(repo.record(), EngineResult.notReady);
        for (var i = 0; i < 3; i++) {
          await poll();
          expect(recordCalls(), 1);
        }
        await poll();
        expect(recordCalls(), 2);
        expect(refusals, [0]);
      },
    );

    test(
      'is superseded quietly when the track is no longer a fresh target',
      () async {
        final repo = start();
        engine.recordResult = le.EngineResult.notReady;

        expect(repo.record(), EngineResult.notReady);
        // A later press landed (or a redo): the track records already.
        engine.nextSnapshot = _rig(
          2,
          state: le.TrackState.recording,
          framesProcessed: 128,
        );
        await poll();

        expect(recordCalls(), 1, reason: 'the retry would finish that take');
        expect(refusals, isEmpty);
        expect(repo.recordRetryPending(0), isFalse);
      },
    );

    test('a frame advance alone is not publication: a buffer period longer '
        'than the poll waits for the ring to settle', () async {
      final repo = start();
      engine
        ..recordResult = le.EngineResult.notReady
        ..commandsAreSettled = false;

      expect(repo.record(), EngineResult.notReady);
      // Block N ends (frames advance) while the emptying, posted after N's
      // drain, still waits for N+1: retrying now would be refused again.
      for (var frames = 1024; frames <= 3072; frames += 1024) {
        engine.nextSnapshot = _rig(2, framesProcessed: frames);
        await poll();
        expect(recordCalls(), 1, reason: 'not published yet');
      }
      engine
        ..recordResult = le.EngineResult.ok
        ..commandsAreSettled = true;
      await poll();
      expect(recordCalls(), 2);
      expect(engine.imageRevisions.keys, [0]);
      expect(refusals, isEmpty);
    });

    test('does not survive an engine lifetime change', () async {
      for (final restart in [false, true]) {
        engine = FakeAudioEngine()..nextSnapshot = _rig(2);
        refusals = [];
        final repo = start();
        engine.recordResult = le.EngineResult.notReady;

        expect(repo.record(), EngineResult.notReady);
        expect(repo.recordRetryPending(0), isTrue);
        // Within the retry window the engine lifetime ends (device loss,
        // restart, Session load all retire it the same way).
        repo.stopEngine();
        if (restart) repo.startEngine(const EngineConfig());
        expect(repo.recordRetryPending(0), isFalse);

        engine
          ..recordResult = le.EngineResult.ok
          ..nextSnapshot = _rig(2, framesProcessed: 128);
        await poll();
        await poll();
        expect(
          recordCalls(),
          1,
          reason: 'no take the player did not press for',
        );
        expect(refusals, isEmpty, reason: 'no toast for the old lifetime');
      }
    });

    test(
      'never finishes a take that started between the poll and the retry',
      () async {
        final repo = start();
        engine.recordResult = le.EngineResult.notReady;

        expect(repo.record(), EngineResult.notReady);
        // The poll's own snapshot still reads EMPTY; the callback applies the
        // player's second press before record() takes its snapshot.
        final before = engine.snapshotCalls;
        engine
          ..recordResult = le.EngineResult.ok
          ..afterSnapshot = () {
            if (engine.snapshotCalls == before + 1) {
              engine.nextSnapshot = _rig(
                2,
                state: le.TrackState.recording,
                framesProcessed: 128,
              );
            }
          };
        await poll();
        engine.afterSnapshot = null;

        expect(recordCalls(), 1, reason: 'a plain record() would finish it');
        expect(refusals, isEmpty);
        expect(repo.recordRetryPending(0), isFalse);
      },
    );

    test('never cancels a Count-in the player started between the poll and the '
        'retry', () async {
      final repo = start();
      engine.recordResult = le.EngineResult.notReady;

      expect(repo.record(), EngineResult.notReady);
      // The player's own second press was deferred into a count-in by the
      // callback after the poll's snapshot and before record()'s.
      final before = engine.snapshotCalls;
      engine
        ..recordResult = le.EngineResult.ok
        ..afterSnapshot = () {
          if (engine.snapshotCalls == before + 1) {
            engine.nextSnapshot = _rig(
              2,
              framesProcessed: 128,
              countInCancelGrace: true,
            );
          }
        };
      await poll();
      engine.afterSnapshot = null;

      expect(engine.cancelledArms, isEmpty, reason: 'that is their press');
      expect(recordCalls(), 1);
      expect(refusals, isEmpty);
      expect(repo.recordRetryPending(0), isFalse);
    });

    test('a refusal that is not a fresh capture is neither retried nor '
        'reported', () async {
      engine.nextSnapshot = _rig(2, state: le.TrackState.playing);
      final repo = start();
      engine.recordResult = le.EngineResult.notReady;

      expect(repo.record(), EngineResult.notReady);
      expect(repo.recordRetryPending(0), isFalse);
      engine.nextSnapshot = _rig(
        2,
        state: le.TrackState.playing,
        framesProcessed: 128,
      );
      await poll();

      expect(recordCalls(), 1);
      expect(refusals, isEmpty);
    });
  });

  test('a press refused while a command waits is not accepted on a loop that '
      'plays', () async {
    engine.nextSnapshot = _rig(2, state: le.TrackState.playing);
    final repo = start();
    engine
      ..recordResult = le.EngineResult.notReady
      ..commandsAreSettled = false;

    expect(repo.record(), EngineResult.notReady);
    expect(repo.recordRetryPending(0), isFalse);
  });

  group('a press behind a command that empties its track', () {
    late LooperRepository repo;

    setUp(() {
      engine.nextSnapshot = _rig(2, state: le.TrackState.playing);
      repo = start();
      engine
        ..emptyPendingChannels = {0}
        ..commandsAreSettled = false;
      expect(repo.record(), EngineResult.ok);
      expect(repo.recordRetryPending(0), isTrue);
      expect(recordCalls(), 0, reason: 'it is not sent yet');
    });

    void empty() => engine
      ..emptyPendingChannels = {}
      ..commandsAreSettled = true
      ..nextSnapshot = _rig(2, framesProcessed: 128);

    test('is sent once the track is empty', () async {
      empty();
      await poll();
      expect(recordCalls(), 1);
      expect(repo.recordRetryPending(0), isFalse);
      expect(refusals, isEmpty);
    });

    test('is owed the retry of an ordinary press', () async {
      empty();
      engine.recordResult = le.EngineResult.notReady;
      await poll();
      expect(repo.recordRetryPending(0), isTrue);
      expect(refusals, isEmpty);
      await poll();
      expect(recordCalls(), 2);
      expect(repo.recordRetryPending(0), isFalse);
      expect(refusals, [0]);
    });

    test('is made again while the rest of the rig has not landed', () async {
      // Settled, but the track's own state is read a moment earlier.
      engine.commandsAreSettled = true;
      await poll();
      expect(repo.recordRetryPending(0), isTrue);
      expect(refusals, isEmpty);
      empty();
      await poll();
      expect(recordCalls(), 1);
      expect(refusals, isEmpty);
    });

    test('is reported when the callback does not answer', () async {
      for (var i = 0; i < 4; i++) {
        await poll();
      }
      expect(recordCalls(), 0);
      expect(repo.recordRetryPending(0), isFalse);
      expect(refusals, [0]);
    });

    test('is reported, and overdubs nothing, when the track keeps its '
        'take', () async {
      engine
        ..emptyPendingChannels = {}
        ..commandsAreSettled = true;
      await poll();
      expect(recordCalls(), 0);
      expect(refusals, [0]);
    });
  });

  test('a punch-in refused on a reversed track is reported as an overdub '
      'refusal, not retried', () async {
    engine.nextSnapshot = _rig(2, state: le.TrackState.playing);
    final repo = start();
    final overdubs = <int>[];
    final sub = repo.overdubRefusals.listen(overdubs.add);
    addTearDown(sub.cancel);
    final noticed = repo.refusalNotices;
    engine.recordResult = le.EngineResult.reversed;
    expect(repo.record(channel: 1), EngineResult.reversed);
    // Counted at once, so a caller can tell the refusal was announced.
    expect(repo.refusalNotices, noticed + 1);
    await poll();
    expect(overdubs, [1]);
    expect(refusals, isEmpty);
    expect(repo.recordRetryPending(1), isFalse);
    // Any other refusal is not an overdub refusal, and announces nothing.
    engine.recordResult = le.EngineResult.invalid;
    repo.record(channel: 1);
    await poll();
    expect(overdubs, [1]);
    expect(repo.refusalNotices, noticed + 1);
  });
}
