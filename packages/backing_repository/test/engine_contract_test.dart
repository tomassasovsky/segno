import 'package:backing_repository/backing_repository.dart';
import 'package:backing_repository/src/engine_contract.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart' as engine;

/// Every engine value maps to the backing value of the same name, and the
/// mapping reaches every backing value.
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
        engine.BackingTransport.values,
        BackingTransport.values,
        (v) => v.toRepo,
      );
      expectSameNames(
        engine.BackingEndEvent.values,
        BackingEndEvent.values,
        (v) => v.toRepo,
      );
    });

    test('an end mode goes both ways as itself', () {
      for (final end in BackingEnd.values) {
        expect(end.toEngine.name, end.name);
        expect(end.toEngine.toRepo, end);
      }
      for (final end in engine.BackingEnd.values) {
        expect(end.toRepo.toEngine, end);
      }
    });
  });
}
