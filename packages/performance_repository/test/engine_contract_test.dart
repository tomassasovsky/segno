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
      expect(kAuditionMaxSeconds, engine.kAuditionMaxSeconds);
    });

    test('a volume reading crosses with both sizes', () {
      expect(
        const engine.VolumeSpace(totalBytes: 65536, freeBytes: 4096).toRepo,
        (totalBytes: 65536, freeBytes: 4096),
      );
    });

    test('render progress crosses with every field', () {
      expect(
        const engine.PerformanceRenderProgress(
          done: false,
          progressPercent: 40,
        ).toRepo,
        (done: false, progressPercent: 40, failed: false),
      );
      expect(
        const engine.PerformanceRenderProgress(
          done: true,
          progressPercent: 100,
          failed: true,
        ).toRepo,
        (done: true, progressPercent: 100, failed: true),
      );
      expect(engine.PerformanceRenderProgress.empty.toRepo, (
        done: true,
        progressPercent: 100,
        failed: false,
      ));
    });

    test("a manifest chain's entries take the engine's canonical form", () {
      final entry = engine.BuiltInEffect(
        type: engine.TrackEffectType.delay,
        enabled: false,
        slotId: 'ab-1',
      ).toJson();
      expect(
        [
          for (final e in effectsFromJson([entry])) e.toJson(),
        ],
        [entry],
      );
      expect(effectsFromJson(null), isEmpty);
      expect(
        () => effectsFromJson([
          {...entry, 'placement': null},
        ]),
        throwsFormatException,
      );
    });

    test("a track's render outcome crosses with its channel", () {
      expect(
        const engine.PerformanceRenderTrackStatus(
          channel: 3,
          succeeded: false,
        ).toRepo,
        (channel: 3, succeeded: false),
      );
    });
  });
}
