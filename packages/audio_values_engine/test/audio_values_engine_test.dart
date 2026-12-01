import 'package:audio_values/audio_values.dart';
import 'package:audio_values_engine/audio_values_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart' as engine;

/// Every engine value maps to the shared value of the same name, and the
/// mapping reaches every shared value.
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

/// Every shared value maps to the engine value of the same name, and back.
void expectRoundTrip<E extends Enum, R extends Enum>(
  List<R> repoValues,
  List<E> engineValues,
  E Function(R) toEngine,
  R Function(E) toRepo,
) {
  for (final value in repoValues) {
    expect(toEngine(value).name, value.name);
    expect(toRepo(toEngine(value)), value);
  }
  for (final value in engineValues) {
    expect(toEngine(toRepo(value)), value);
  }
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
    });

    test('values that go both ways come back as themselves', () {
      expectRoundTrip(
        LooperMode.values,
        engine.LooperMode.values,
        (v) => v.toEngine,
        (v) => v.toRepo,
      );
      expectRoundTrip(
        TempoSource.values,
        engine.TempoSource.values,
        (v) => v.toEngine,
        (v) => v.toRepo,
      );
      expectRoundTrip(
        HistoryKind.values,
        engine.HistoryKind.values,
        (v) => v.toEngine,
        (v) => v.toRepo,
      );
    });

    test('persisted looper mode codes are the engine codes', () {
      for (final value in LooperMode.values) {
        expect(value.code, value.toEngine.code);
      }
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
      expect(history.toEngine.imageCount, history.imageCount);
      expect(history.toEngine.redoCount, history.redoCount);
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
  });
}
