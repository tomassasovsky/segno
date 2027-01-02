import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' show PumpedNativeEngine;

/// Record comes right behind a Clear, or an Undo that empties the track, before
/// the callback ran either: two MIDI messages, or a pedal that does both.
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

    /// The block that empties the track, and the polls that press again.
    void settle() {
      for (var i = 0; i < 4; i++) {
        block(frames: 64, input: .5);
      }
    }

    void loop(int channel) {
      expect(repository.record(channel: channel), EngineResult.ok);
      block(input: .5);
      expect(repository.record(channel: channel), EngineResult.ok);
      block();
      block();
    }

    /// Plays input 1 through a delay, which its takes record and keep.
    Future<void> playThroughDelay() async {
      expect(
        repository.setMonitorEffects(
          input: 0,
          effects: [
            BuiltInEffect(
              type: TrackEffectType.delay,
              placement: FxPlacement.pre,
            ),
          ],
        ),
        EngineResult.ok,
      );
      final driver = Timer.periodic(
        const Duration(milliseconds: 1),
        (_) => engine.pump(frames: 0),
      );
      expect(await repository.settleFxRecipes(), EngineResult.ok);
      driver.cancel();
    }

    /// Record right behind the Clear of [channel].
    void clearAndRecord({int channel = 0}) {
      expect(repository.clear(channel: channel), EngineResult.ok);
      expect(repository.record(channel: channel), EngineResult.ok);
      expect(repository.recordRetryPending(channel), isTrue);
    }

    TrackState stateOf(int channel) => repository.state.tracks[channel].state;

    for (final tracks in [1, 2]) {
      for (final soundStart in [false, true]) {
        test('starts a take for a Record in the block of its Clear '
            '(loops: $tracks, sound start: $soundStart)', () {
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
          clearAndRecord();
          block(frames: 64);
          expect(repository.recordRetryPending(0), isFalse);
          block(frames: 64, input: .5);
          expect(stateOf(0), TrackState.recording);
          expect(refusals, isEmpty);
        });
      }
    }

    test(
      'starts a take with its effects where the cleared one had effects',
      () async {
        await playThroughDelay();
        loop(0);
        loop(1);
        expect(repository.laneEffects(0, 0), hasLength(1));
        clearAndRecord();
        settle();
        expect(stateOf(0), TrackState.recording);
        expect(repository.laneEffects(0, 0), hasLength(1));
        expect(refusals, isEmpty);
      },
    );

    for (final overdub in [false, true]) {
      test('starts a take with its effects where a Clear ended '
          '${overdub ? 'an overdub' : 'a recording'}', () async {
        await playThroughDelay();
        loop(1);
        if (overdub) loop(0);
        expect(repository.record(), EngineResult.ok);
        block(frames: 64, input: .5);
        block(frames: 64, input: .5);
        expect(
          stateOf(0),
          overdub ? TrackState.overdubbing : TrackState.recording,
        );
        clearAndRecord();
        settle();
        expect(stateOf(0), TrackState.recording);
        expect(repository.laneEffects(0, 0), hasLength(1));
        expect(refusals, isEmpty);
      });
    }

    for (final recording in [false, true]) {
      test('starts a take behind the Undo that empties '
          '${recording ? 'a recording' : 'a loop'}', () {
        loop(1);
        if (recording) {
          expect(repository.record(), EngineResult.ok);
          block(frames: 64, input: .5);
        } else {
          loop(0);
        }
        expect(repository.undo(), EngineResult.ok);
        expect(repository.record(), EngineResult.ok);
        expect(repository.recordRetryPending(0), isTrue);
        settle();
        expect(stateOf(0), TrackState.recording);
        expect(refusals, isEmpty);
      });
    }

    test(
      'leaves a refused overdub to its caller while a command waits',
      () async {
        loop(0);
        unawaited(repository.editLength(channel: 0, edit: LengthEdit.doubled));
        expect(repository.record(), EngineResult.notReady);
        expect(repository.recordRetryPending(0), isFalse);
        settle();
        expect(stateOf(0), TrackState.playing);
      },
    );

    for (final cleared in [false, true]) {
      test('records the track pressed last, beside a loop '
          '(cleared as well: $cleared)', () {
        [0, 2, if (cleared) 1].forEach(loop);
        clearAndRecord();
        if (cleared) {
          clearAndRecord(channel: 1);
        } else {
          expect(repository.record(channel: 1), EngineResult.ok);
        }
        expect(repository.recordRetryPending(0), isFalse);
        settle();
        expect(stateOf(0), TrackState.empty);
        // Beside a loop this short the take may be full already.
        expect(stateOf(1), anyOf(TrackState.recording, TrackState.overdubbing));
        expect(refusals, isEmpty);
      });
    }

    test('starts no take when a Clear all waits behind the Record', () async {
      loop(0);
      loop(1);
      clearAndRecord();
      final ready = repository.clearAllReady;
      expect(ready, isNotNull);
      block(frames: 64);
      expect(await ready, isTrue);
      // The app names the tracks that still hold something.
      expect(stateOf(0), TrackState.empty);
      expect(repository.clearAll([1]), EngineResult.ok);
      settle();
      expect(stateOf(0), TrackState.empty);
      // The first Undo takes the Clear all back, the second the Clear.
      expect(repository.undo(), EngineResult.ok);
      settle();
      expect(repository.undo(), EngineResult.ok);
      settle();
      expect(stateOf(0), TrackState.playing);
      expect(refusals, isEmpty);
    });

    test('keeps the take an Undo brings back from a cleared overdub', () {
      loop(1);
      loop(0);
      expect(repository.record(), EngineResult.ok);
      block(frames: 64, input: .5);
      expect(repository.clear(), EngineResult.ok);
      expect(repository.undo(), EngineResult.ok);
      expect(repository.record(), EngineResult.notReady);
      expect(repository.recordRetryPending(0), isFalse);
      settle();
      expect(stateOf(0), TrackState.stopped);
      expect(repository.state.tracks[0].hasContent, isTrue);
    });

    test('starts a take when a level changed just before', () {
      loop(0);
      loop(1);
      repository.setVolume(0.5);
      clearAndRecord();
      settle();
      expect(stateOf(0), TrackState.recording);
      expect(refusals, isEmpty);
    });

    test('starts no take for a press that asks only for an overdub', () {
      loop(0);
      loop(1);
      expect(repository.clear(), EngineResult.ok);
      expect(repository.record(resume: false), EngineResult.notReady);
      settle();
      expect(stateOf(0), TrackState.empty);
    });

    test('says once why the take is refused when it is made', () async {
      final speedRefusals = <int>[];
      repository.speedRecordRefusals.listen(speedRefusals.add);
      loop(0);
      loop(1);
      unawaited(repository.setSpeed(SpeedFactor.half));
      settle();
      final notices = repository.refusalNotices;
      clearAndRecord();
      settle();
      await pumpEventQueue();
      expect(stateOf(0), TrackState.empty);
      expect(speedRefusals, [0]);
      expect(refusals, isEmpty);
      expect(repository.refusalNotices, notices + 1);
    });

    test('starts no take for two Records behind one Clear', () {
      loop(0);
      loop(1);
      clearAndRecord();
      expect(repository.record(), EngineResult.ok);
      expect(repository.recordRetryPending(0), isFalse);
      settle();
      expect(stateOf(0), TrackState.empty);
      expect(refusals, isEmpty);
    });

    test('starts no take when an Undo from another track restores the cleared '
        'group', () {
      for (var channel = 0; channel < 3; channel++) {
        loop(channel);
      }
      repository.clearAll([0, 1]);
      expect(repository.record(channel: 1), EngineResult.ok);
      expect(repository.recordRetryPending(1), isTrue);
      repository.undo(channel: 2);
      expect(repository.recordRetryPending(1), isFalse);
      settle();
      expect(stateOf(0), isNot(TrackState.recording));
      expect(stateOf(1), isNot(TrackState.recording));
      expect(refusals, isEmpty);
    });

    final later = <String, void Function(LooperRepository)>{
      'Clear': (repository) => repository.clear(),
      'Clear all': (repository) => repository.clearAll([0, 1]),
      'Undo': (repository) => repository.undo(),
      'Undo of Clear all': (repository) => repository.undoClearAll(),
      'Redo': (repository) => repository.redo(),
      'Peel': (repository) => repository.peel(),
      'Play': (repository) => repository.play(),
      'Stop': (repository) => repository.stopTrack(),
      'Stop as Track stop says': (repository) =>
          repository.stopTrackWhen(TrackStop.now),
      'Rec Stop': (repository) => repository.stopRecordControl(channel: 0),
      'Rec Stop that parks': (repository) =>
          repository.stopRecordPark(channel: 0),
      'cancelled arm': (repository) => repository.cancelArm(channel: 0),
      'Stop of the whole rig': (repository) => repository.cancelCountIn(),
      'finished take': (repository) => repository.finalizeTake(channel: 0),
      'stopped engine': (repository) => repository.stopEngine(),
    };
    for (final MapEntry(key: name, value: act) in later.entries) {
      test('starts no take when a $name follows the Record', () {
        loop(0);
        loop(1);
        clearAndRecord();
        act(repository);
        expect(repository.recordRetryPending(0), isFalse);
        settle();
        expect(stateOf(0), isNot(TrackState.recording));
        expect(refusals, isEmpty);
      });
    }
  });
}
