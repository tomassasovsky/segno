import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/cubit/loop_notes_cubit.dart';
import 'package:segno_engine/segno_engine.dart' show TrackSnapshot;
import 'package:segno_engine/segno_engine.dart' as le;

import '../../helpers/helpers.dart';

void main() {
  test("follows a track's notes, keeps the last ones while new ones are "
      'looked for, and stops when closed', () {
    fakeAsync((async) {
      final engine = FakeAudioEngine();
      engine.nextSnapshot = engine.nextSnapshot.copyWith(
        tracks: [
          const TrackSnapshot(
            state: le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: 48000,
            undoDepth: 0,
            rms: 0,
            peak: 0,
          ),
        ],
      );
      final looper = LooperRepository(
        engine: engine,
        ticker: const Stream.empty(),
      )..startEngine(const EngineConfig());
      async.flushMicrotasks();

      engine.loopNotes[0] = null;
      final cubit = LoopNotesCubit(repository: looper, channel: 0);
      final seen = <List<LoopNote>>[];
      cubit.stream.listen((state) => seen.add(state.notes));
      expect(cubit.state.notes, isEmpty);

      engine.loopNotes[0] = Float32List.fromList([0.25, 0.5]);
      async.elapse(LoopNotesCubit.interval * 3);
      expect(seen, [
        [const LoopNote(played: 0.25, heard: 0.5)],
      ]);

      engine.loopNotes[0] = null;
      async.elapse(LoopNotesCubit.interval);
      expect(cubit.state.notes, hasLength(1));

      engine.loopNotes[0] = Float32List(0);
      async.elapse(LoopNotesCubit.interval);
      expect(cubit.state.notes, isEmpty);

      unawaited(cubit.close());
      expect(async.periodicTimerCount, 0);
    });
  });
}
