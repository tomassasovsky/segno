@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:looper_repository/src/engine_contract.dart';
import 'package:segno_engine/segno_engine.dart' show PumpedNativeEngine;
import 'package:segno_engine/segno_engine.dart' as le;

/// One actual-native length edit through the repository (#1168 Part 1): two
/// imported 128-frame tracks (Sync, so a Double can make a 2x track and
/// neither re-clocks the rig), the second positional so the kept image is
/// identifiable.
void main() {
  late PumpedNativeEngine engine;
  late LooperRepository repository;
  late StreamController<void> ticks;
  late Timer callback;
  final positional = Float32List.fromList([
    for (var i = 0; i < 128; i++) (i + 1) / 128,
  ]);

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
    // Sync: a Double makes a 2x track, which Multi does not hold (SEG-200).
    expect(engine.setLooperMode(le.LooperMode.sync), le.EngineResult.ok);
    engine.pump(frames: 0);
    expect(
      engine.importTrack(0, Float32List.fromList(List.filled(128, .5))),
      le.EngineResult.ok,
    );
    expect(engine.importTrack(1, positional), le.EngineResult.ok);
    expect(engine.commitSession(128, loopBeats: 0), le.EngineResult.ok);
    expect(engine.play(), le.EngineResult.ok);
    engine.pump(frames: 0);
    // The callback answers the receipt while the test awaits it.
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

  test('a Double completes with the callback receipt; the projection follows '
      'and undo restores the length', () async {
    final subscription = repository.looperState.listen((_) {});
    addTearDown(subscription.cancel);
    await Future<void>.delayed(Duration.zero);

    expect(
      await repository.editLength(channel: 1, edit: LengthEdit.doubled),
      EngineResult.ok,
    );
    ticks.add(null);
    var track = repository.state.tracks[1];
    expect(track.lengthFrames, 256);
    expect(track.multiple, 2);
    expect(track.syncDivisor, 0);
    expect(track.undoDepth, 1);
    expect(track.peelDepth, 0);
    final doubled = engine.exportTrack(1);
    expect(doubled.sublist(0, 128), positional);
    expect(doubled.sublist(128), positional);

    // Track 0 is the primary and track 1 depends on it: its length cannot
    // change.
    expect(
      await repository.editLength(channel: 0, edit: LengthEdit.firstHalf),
      EngineResult.modeMismatch,
    );

    expect(
      await repository.editLength(channel: 1, edit: LengthEdit.lastHalf),
      EngineResult.ok,
    );
    ticks.add(null);
    track = repository.state.tracks[1];
    expect(track.lengthFrames, 128);
    expect(track.multiple, 1);
    expect(track.undoDepth, 2);

    // Undo is a posted command: the projection follows once it lands.
    expect(repository.undo(channel: 1), EngineResult.ok);
    for (var i = 0; i < 50; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
      ticks.add(null);
      if (repository.state.tracks[1].lengthFrames == 256) break;
    }
    track = repository.state.tracks[1];
    expect(track.lengthFrames, 256);
    expect(track.multiple, 2);
    expect(track.redoDepth, 1);
    expect(engine.exportTrack(1), doubled);
  });

  test('length edits survive save and recall: Redo and Undo put back each '
      'image at its own length (#1168 Part 2)', () async {
    final subscription = repository.looperState.listen((_) {});
    addTearDown(subscription.cancel);
    await Future<void>.delayed(Duration.zero);
    Future<void> settle(int lengthFrames) async {
      for (var i = 0; i < 50; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
        ticks.add(null);
        if (engine.snapshot().tracks[1].lengthFrames == lengthFrames) break;
      }
      expect(engine.snapshot().tracks[1].lengthFrames, lengthFrames);
    }

    expect(
      await repository.editLength(channel: 1, edit: LengthEdit.doubled),
      EngineResult.ok,
    );
    final doubled = engine.exportTrack(1);
    expect(
      await repository.editLength(channel: 1, edit: LengthEdit.lastHalf),
      EngineResult.ok,
    );
    expect(repository.undo(channel: 1), EngineResult.ok);
    await settle(256);

    // Save: each image at its own length, each edit with its map.
    final exported = engine.exportHistory(1);
    const history = TrackHistory([
      HistoryEntry(HistoryKind.length),
      HistoryEntry(HistoryKind.length, start: 128),
    ], undoCount: 1);
    expect(exported, history.toEngine);
    final layers = [
      for (var o = 0; o < history.imageCount; o++) engine.exportLayer(1, 0, o),
    ];
    expect([for (final l in layers) l.length], [128, 256, 128]);
    expect(exported.lengthMalformation([128, 256, 128]), isNull);
    final base = engine.exportTrack(0);

    SessionRigLane lane(List<Float32List> layers, TrackHistory history) =>
        SessionRigLane(
          lane: 0,
          layers: [for (final pcm in layers) RecordedSamples(pcm)],
          volume: 1,
          muted: false,
          outputMask: 1,
          inputChannel: 0,
          history: history,
        );
    await repository.applySession(
      SessionRig(
        baseLengthFrames: 128,
        looperMode: LooperMode.sync,
        tracks: [
          SessionRigTrack(
            fadeAmount: 1,
            reversed: false,
            channel: 0,
            lanes: [
              lane([base], TrackHistory.none),
            ],
          ),
          SessionRigTrack(
            fadeAmount: 1,
            reversed: false,
            channel: 1,
            lanes: [lane(layers, history)],
          ),
        ],
      ),
    );
    var recalled = engine.snapshot().tracks[1];
    expect(recalled.state, le.TrackState.stopped);
    expect(recalled.lengthFrames, 256);
    expect(recalled.multiple, 2);
    expect(recalled.undoDepth, 1);
    expect(recalled.redoDepth, 1);
    expect(engine.exportHistory(1), exported);
    expect(engine.exportTrack(1), doubled);

    // Redo re-applies the Last half; two Undos walk back to the original.
    expect(repository.redo(channel: 1), EngineResult.ok);
    await settle(128);
    expect(engine.exportTrack(1), positional);
    expect(repository.undo(channel: 1), EngineResult.ok);
    await settle(256);
    expect(engine.exportTrack(1), doubled);
    expect(repository.undo(channel: 1), EngineResult.ok);
    await settle(128);
    expect(engine.exportTrack(1), positional);
    recalled = engine.snapshot().tracks[1];
    expect(recalled.undoDepth, 0);
    expect(recalled.redoDepth, 2);
    expect(recalled.multiple, 1);
  });

  test('Undo taps queued behind an overdub stop at the length edit, and that '
      'is reported (#1168 Part 3)', () async {
    final subscription = repository.looperState.listen((_) {});
    addTearDown(subscription.cancel);
    final reported = <int>[];
    final refusals = repository.lengthHistoryRefusals.listen(reported.add);
    addTearDown(refusals.cancel);
    expect(
      await repository.editLength(channel: 1, edit: LengthEdit.doubled),
      EngineResult.ok,
    );
    ticks.add(null);
    // One overdub pass on the doubled track, its layer still landing.
    expect(engine.record(channel: 1), le.EngineResult.ok); // punch in
    engine.pump(frames: 3, input: .25);
    expect(engine.record(channel: 1), le.EngineResult.ok); // punch out
    engine.pump(frames: 0);
    // The first tap removes the pass; the second reaches the Double, which
    // only an explicit tap undoes.
    expect(repository.undo(channel: 1), EngineResult.ok);
    expect(repository.undo(channel: 1), EngineResult.ok);
    for (var i = 0; i < 50 && reported.isEmpty; i++) {
      engine.pump(frames: 128);
      ticks.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(reported, [1]);
    expect(repository.state.tracks[1].lengthFrames, 256);
    // The explicit tap then undoes the Double, and nothing more is said.
    expect(repository.undo(channel: 1), EngineResult.ok);
    for (var i = 0; i < 50; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
      ticks.add(null);
      if (repository.state.tracks[1].lengthFrames == 128) break;
    }
    expect(repository.state.tracks[1].lengthFrames, 128);
    expect(reported, [1]);
  });

  test('a length edit is refused while a Session is being applied', () async {
    final rig = SessionRig(
      baseLengthFrames: 128,
      tracks: [
        SessionRigTrack(
          fadeAmount: 1,
          reversed: false,
          channel: 0,
          lanes: [
            SessionRigLane(
              lane: 0,
              layers: [
                RecordedSamples(Float32List.fromList(List.filled(128, .5))),
              ],
              volume: 1,
              muted: false,
              outputMask: 1,
              inputChannel: 0,
            ),
          ],
        ),
      ],
    );
    final replaced = repository.applySession(rig);
    expect(
      await repository.editLength(channel: 0, edit: LengthEdit.doubled),
      EngineResult.notReady,
    );
    await replaced;
    // The recalled track is the only content: its Double re-clocks the rig.
    expect(
      await repository.editLength(channel: 0, edit: LengthEdit.doubled),
      EngineResult.ok,
    );
    expect(engine.snapshot().masterLengthFrames, 256);
  });

  test('a Clear all pressed behind a length edit waits for it, then clears '
      'every track as one undoable clear (SEG-294)', () async {
    callback.cancel();
    final subscription = repository.looperState.listen((_) {});
    addTearDown(subscription.cancel);
    expect(repository.clearAllReady, isNull);

    final edit = repository.editLength(channel: 1, edit: LengthEdit.doubled);
    await Future<void>.delayed(Duration.zero);
    final ready = repository.clearAllReady;
    expect(ready, isNotNull);

    engine.pump(frames: 0);
    ticks.add(null);
    expect(await ready, isTrue);
    expect(await edit, EngineResult.ok);
    expect(repository.clearAllReady, isNull);
    expect(repository.clearAll([0, 1]), EngineResult.ok);
    engine.pump(frames: 0);
    ticks.add(null);
    expect(repository.state.tracks.where((track) => track.hasContent), isEmpty);

    expect(repository.undoClearAll(), EngineResult.ok);
    engine.pump(frames: 0);
    ticks.add(null);
    expect(
      [for (final track in repository.state.tracks.take(2)) track.lengthFrames],
      [128, 256],
    );
  });
}
