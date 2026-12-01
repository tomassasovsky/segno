import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:looper_repository/src/engine_contract.dart';
import 'package:segno_engine/segno_engine.dart' as engine;

/// Every engine value maps to the looper value of the same name, and the
/// mapping reaches every looper value.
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

/// Every looper value maps to the engine value of the same name, and back.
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
    test('values that go both ways come back as themselves', () {
      expectRoundTrip(
        TempoSource.values,
        engine.TempoSource.values,
        (v) => v.toEngine,
        (v) => v.toRepo,
      );
      expectRoundTrip(
        GridDivision.values,
        engine.GridDivision.values,
        (v) => v.toEngine,
        (v) => v.toRepo,
      );
      expectRoundTrip(
        ClickMode.values,
        engine.ClickMode.values,
        (v) => v.toEngine,
        (v) => v.toRepo,
      );
      expectRoundTrip(
        LooperMode.values,
        engine.LooperMode.values,
        (v) => v.toEngine,
        (v) => v.toRepo,
      );
      expectRoundTrip(
        SpeedFactor.values,
        engine.SpeedFactor.values,
        (v) => v.toEngine,
        (v) => v.toRepo,
      );
      expectRoundTrip(
        PitchMode.values,
        engine.PitchMode.values,
        (v) => v.toEngine,
        (v) => v.toRepo,
      );
    });

    test('values read from the engine keep their names', () {
      expectSameNames(
        engine.TrackState.values,
        TrackState.values,
        (v) => v.toRepo,
      );
      expectSameNames(
        engine.TempoFollowState.values,
        TempoFollowState.values,
        (v) => v.toRepo,
      );
      expectSameNames(
        engine.LooperModeGate.values,
        LooperModeGate.values,
        (v) => v.toRepo,
      );
      expectSameNames(
        engine.PendingLaunchAction.values,
        PendingLaunchAction.values,
        (v) => v.toRepo,
      );
      expectSameNames(
        engine.EngineResult.values,
        EngineResult.values,
        (v) => v.toRepo,
      );
      expectSameNames(
        engine.ReopenOutcome.values,
        ReopenOutcome.values,
        (v) => v.toRepo,
      );
      expectSameNames(
        engine.LaneCacheState.values,
        LaneCacheState.values,
        (v) => v.toRepo,
      );
    });

    test('values sent to the engine keep their names', () {
      for (final value in RecordTiming.values) {
        expect(value.toEngine.name, value.name);
      }
      expect(RecordTiming.values.length, engine.RecordTiming.values.length);
      for (final value in RecordStartEditKind.values) {
        expect(value.toEngine.name, value.name);
      }
      expect(
        RecordStartEditKind.values.length,
        engine.RecordStartEditKind.values.length,
      );
      for (final value in LengthEdit.values) {
        expect(value.toEngine.name, value.name);
      }
      expect(LengthEdit.values.length, engine.LengthEdit.values.length);
      for (final value in HistoryKind.values) {
        expect(value.toEngine.name, value.name);
      }
      expect(HistoryKind.values.length, engine.HistoryKind.values.length);
    });

    test('persisted codes are the engine codes', () {
      for (final value in ClickMode.values) {
        expect(value.code, value.toEngine.code);
      }
      for (final value in GridDivision.values) {
        expect(value.code, value.toEngine.code);
      }
      for (final value in LooperMode.values) {
        expect(value.code, value.toEngine.code);
      }
      for (final value in RecordTiming.values) {
        expect(value.code, value.toEngine.code);
      }
      for (final value in PitchMode.values) {
        expect(value.code, value.toEngine.code);
      }
      for (final value in HistoryKind.values) {
        expect(value.code, value.toEngine.code);
      }
    });

    test('a record timing splits into the engine gate and division', () {
      for (final value in RecordTiming.values) {
        expect(value.toEngine.quantize, value.quantize);
        expect(value.toEngine.division, value.division.toEngine);
      }
    });

    test('a native result code reads as the engine reads it', () {
      expect(engineResultOfCode(0), EngineResult.ok);
      expect(engineResultOfCode(-7), EngineResult.modeMismatch);
      expect(engineResultOfCode(-22), EngineResult.wouldClear);
      expect(engineResultOfCode(-99), EngineResult.invalid);
    });

    test('a Fade image crosses with every field', () {
      const image = FadeImage(
        amount: 0.25,
        target: 0.5,
        fullTravelSeconds: 2,
        lifetime: 3,
        generation: 4,
      );
      expect(
        image.toEngine,
        const engine.FadeImage(
          amount: 0.25,
          target: 0.5,
          fullTravelSeconds: 2,
          lifetime: 3,
          generation: 4,
        ),
      );
      expect(image.toEngine.toRepo, image);
    });

    test('a history crosses with every entry and its split', () {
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
      expect(history.toEngine.imageCount, history.imageCount);
      expect(engine.TrackHistory.maxImages, TrackHistory.maxImages);
    });

    test('the limits are the engine limits', () {
      expect(kMaxChannels, engine.kMaxChannels);
      expect(kMaxLanes, engine.kMaxLanes);
      expect(kMaxOutputBuses, engine.kMaxOutputBuses);
      expect(kMaxTracks, engine.kMaxTracks);
      expect(kTrackEffectMax, engine.kTrackEffectMax);
      expect(kInputTrimStepDb, engine.kInputTrimStepDb);
      expect(kMaxInputTrimDb, engine.kMaxInputTrimDb);
      expect(kMinInputTrimDb, engine.kMinInputTrimDb);
    });
  });
}
