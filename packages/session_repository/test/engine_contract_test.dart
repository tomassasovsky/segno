import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart' as engine;
import 'package:session_repository/src/engine_contract.dart';

void main() {
  group('engine contract', () {
    test('a playing audition state crosses with every field', () {
      const state = engine.AuditionState(
        epoch: 2,
        frames: 100,
        position: 40,
        outputs: 0x5,
      );
      final repo = state.toRepo;
      expect(repo.frames, 100);
      expect(repo.position, 40);
      expect(repo.outputs, 0x5);
      expect(repo.pairs, state.pairs);
      expect(repo.playing, isTrue);
      expect(repo.playing, state.playing);
    });

    test('a stopped audition state crosses as nothing playing', () {
      const state = engine.AuditionState(epoch: 3);
      final repo = state.toRepo;
      expect(repo.frames, 0);
      expect(repo.position, 0);
      expect(repo.outputs, 0);
      expect(repo.pairs, isEmpty);
      expect(repo.pairs, state.pairs);
      expect(repo.playing, isFalse);
      expect(repo.playing, state.playing);
    });
  });
}
