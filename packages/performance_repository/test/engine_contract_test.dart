import 'package:flutter_test/flutter_test.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:performance_repository/src/engine_contract.dart';
import 'package:segno_engine/segno_engine.dart' as engine;

/// Every engine value maps to the performance value of the same name, and the
/// mapping reaches every performance value.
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
        engine.TrackState.values,
        TrackState.values,
        (v) => v.toRepo,
      );
      expectSameNames(
        engine.PerfStopReason.values,
        PerfStopReason.values,
        (v) => v.toRepo,
      );
    });

    test('an audition start crosses with every field', () {
      const start = engine.AuditionStart(
        result: engine.EngineResult.alreadyRunning,
        frames: 10,
        rate: 48000,
        sourceRate: 44100,
        truncated: true,
        cancelled: true,
      );
      expect(
        start.toRepo,
        const AuditionStart(
          result: EngineResult.alreadyRunning,
          frames: 10,
          rate: 48000,
          sourceRate: 44100,
          truncated: true,
          cancelled: true,
        ),
      );
    });
  });
}
