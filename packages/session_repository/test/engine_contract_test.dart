import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart' as engine;
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/src/engine_contract.dart';

/// Every engine value maps to the session value of the same name, and the
/// mapping reaches every session value.
void expectSameNames<E extends Enum, R extends Enum>(
  List<E> engineValues,
  List<R> repoValues,
  R Function(E) toRepo,
) {
  expect(
    [for (final value in engineValues) toRepo(value).name],
    [for (final value in engineValues) value.name],
  );
  expect({for (final value in engineValues) toRepo(value)}, repoValues.toSet());
}

void main() {
  group('engine contract', () {
    test('values read from the engine keep their names', () {
      expectSameNames(
        engine.EngineResult.values,
        EngineResult.values,
        (v) => v.toRepo,
      );
      expectSameNames(
        engine.LooperMode.values,
        LooperMode.values,
        (v) => v.toRepo,
      );
      expectSameNames(
        engine.TempoSource.values,
        TempoSource.values,
        (v) => v.toRepo,
      );
      expectSameNames(
        engine.HistoryKind.values,
        HistoryKind.values,
        (v) => v.toRepo,
      );
    });

    test('history kinds go both ways with their wire codes', () {
      for (final kind in HistoryKind.values) {
        expect(kind.toEngine.toRepo, kind);
        expect(kind.toEngine.code, kind.code);
      }
    });

    test('a history crosses both ways with every entry and its split', () {
      const history = TrackHistory([
        HistoryEntry(HistoryKind.layer),
        HistoryEntry(HistoryKind.length, start: 128),
        HistoryEntry(HistoryKind.peel, skipped: 1),
      ], undoCount: 2);
      expect(
        history.toEngine,
        const engine.TrackHistory([
          engine.HistoryEntry(engine.HistoryKind.layer),
          engine.HistoryEntry(engine.HistoryKind.length, start: 128),
          engine.HistoryEntry(engine.HistoryKind.peel, skipped: 1),
        ], undoCount: 2),
      );
      expect(history.toEngine.toRepo, history);
      expect(engine.TrackHistory.maxImages, TrackHistory.maxImages);
    });

    test("a history's checks are the engine's", () {
      const clean = TrackHistory([
        HistoryEntry(HistoryKind.length),
        HistoryEntry(HistoryKind.length, start: 4),
      ], undoCount: 1);
      expect(clean.malformation, isNull);
      expect(clean.lengthMalformation([8, 16, 8]), isNull);
      expect(
        clean.lengthMalformation([8, 16]),
        clean.toEngine.lengthMalformation([8, 16]),
      );
      const bounced = TrackHistory([
        HistoryEntry(HistoryKind.bounce),
      ], undoCount: 1);
      expect(bounced.malformation, bounced.toEngine.malformation);
      expect(bounced.malformation, contains('Bounce'));
    });

    test('an audition start crosses with every field', () {
      const start = engine.AuditionStart(
        result: engine.EngineResult.notReady,
        frames: 10,
        rate: 48000,
        sourceRate: 44100,
        truncated: true,
        cancelled: true,
      );
      expect(
        start.toRepo,
        const AuditionStart(
          result: EngineResult.notReady,
          frames: 10,
          rate: 48000,
          sourceRate: 44100,
          truncated: true,
          cancelled: true,
        ),
      );
      expect(kAuditionMaxSeconds, engine.kAuditionMaxSeconds);
    });

    test('an audition state crosses with every field', () {
      const state = engine.AuditionState(
        epoch: 2,
        frames: 100,
        position: 40,
        outputs: 0x5,
      );
      expect(
        state.toRepo,
        const AuditionState(epoch: 2, frames: 100, position: 40, outputs: 0x5),
      );
      expect(state.toRepo.pairs, state.pairs);
      expect(state.toRepo.playing, state.playing);
    });
  });
}
