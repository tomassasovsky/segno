import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/looper/cubit/looper_notices_cubit.dart';

class _MockLooper extends Mock implements LooperRepository;

/// The kinds a stream of plain channels brings; the two of Auto loop
/// detection come from one stream of [TakeSnap]s.
final Set<TrackNoticeKind> trackKinds = TrackNoticeKind.values
    .toSet()
    .difference({
      TrackNoticeKind.autoLoopDetected,
      TrackNoticeKind.autoLoopDetectedNoUndo,
    });

void main() {
  late _MockLooper looper;
  late StreamController<RecoveryRefusal> recoveries;
  late Map<TrackNoticeKind, StreamController<int>> tracks;
  late StreamController<TakeSnap> snaps;
  late StreamController<List<int>> faults;
  late StreamController<EngineResult> taps;

  setUp(() {
    looper = _MockLooper();
    recoveries = StreamController<RecoveryRefusal>.broadcast();
    tracks = {
      for (final kind in trackKinds) kind: StreamController<int>.broadcast(),
    };
    faults = StreamController<List<int>>.broadcast();
    taps = StreamController<EngineResult>.broadcast();
    when(() => looper.tapTempoRefusals).thenAnswer((_) => taps.stream);
    when(() => looper.outputFaults).thenAnswer((_) => faults.stream);
    when(() => looper.recoveryRefusals).thenAnswer((_) => recoveries.stream);
    when(() => looper.recordingInputRequired)
        .thenAnswer((_) => tracks[TrackNoticeKind.inputRequired]!.stream);
    when(() => looper.recordRefusals)
        .thenAnswer((_) => tracks[TrackNoticeKind.recordRefused]!.stream);
    when(() => looper.memoryRefusals)
        .thenAnswer((_) => tracks[TrackNoticeKind.memoryFull]!.stream);
    when(() => looper.overdubRefusals)
        .thenAnswer((_) => tracks[TrackNoticeKind.overdubRefused]!.stream);
    when(() => looper.speedRecordRefusals)
        .thenAnswer((_) => tracks[TrackNoticeKind.speedRecordRefused]!.stream);
    when(
      () => looper.transposeRecordRefusals,
    ).thenAnswer((_) => tracks[TrackNoticeKind.transposeRecordRefused]!.stream);
    when(() => looper.fxTakePrinted)
        .thenAnswer((_) => tracks[TrackNoticeKind.fxTakePrinted]!.stream);
    when(
      () => looper.lengthHistoryRefusals,
    ).thenAnswer((_) => tracks[TrackNoticeKind.lengthHistoryRefused]!.stream);
    snaps = StreamController<TakeSnap>.broadcast();
    when(() => looper.takeSnaps).thenAnswer((_) => snaps.stream);
  });

  tearDown(() async {
    await recoveries.close();
    await snaps.close();
    await faults.close();
    await taps.close();
    for (final controller in tracks.values) {
      await controller.close();
    }
  });

  LooperNoticesCubit build() => LooperNoticesCubit(repository: looper);

  const refusal = RecoveryRefusal(
    action: RecoveryAction.undo,
    result: EngineResult.notReady,
  );

  group('LooperNoticesCubit', () {
    test('starts with nothing to say', () {
      expect(build().state, isNull);
    });

    blocTest<LooperNoticesCubit, LooperNotice?>(
      'says a refused undo, twice when it is refused twice',
      build: build,
      act: (_) => recoveries
        ..add(refusal)
        ..add(refusal),
      expect: () => const [
        RecoveryRefusedNotice(serial: 1, refusal: refusal),
        RecoveryRefusedNotice(serial: 2, refusal: refusal),
      ],
    );

    blocTest<LooperNoticesCubit, LooperNotice?>(
      'numbers notices across every stream',
      build: build,
      act: (_) async {
        recoveries.add(refusal);
        await pumpEventQueue();
        tracks[TrackNoticeKind.recordRefused]!.add(1);
        await pumpEventQueue();
        tracks[TrackNoticeKind.recordRefused]!.add(1);
      },
      expect: () => const [
        RecoveryRefusedNotice(serial: 1, refusal: refusal),
        TrackLooperNotice(
          serial: 2,
          kind: TrackNoticeKind.recordRefused,
          channel: 1,
        ),
        TrackLooperNotice(
          serial: 3,
          kind: TrackNoticeKind.recordRefused,
          channel: 1,
        ),
      ],
    );

    blocTest<LooperNoticesCubit, LooperNotice?>(
      'says a refused tempo tap and why',
      build: build,
      act: (_) => taps.add(EngineResult.capacity),
      expect: () => const [
        TapTempoRefusedNotice(serial: 1, result: EngineResult.capacity),
      ],
    );

    for (final kind in trackKinds) {
      blocTest<LooperNoticesCubit, LooperNotice?>(
        'says ${kind.name} on its track',
        build: build,
        act: (_) => tracks[kind]!.add(3),
        expect: () => [TrackLooperNotice(serial: 1, kind: kind, channel: 3)],
      );
    }

    blocTest<LooperNoticesCubit, LooperNotice?>(
      'says a trimmed first loop, and whether Undo returns the press',
      build: build,
      act: (_) => snaps
        ..add((channel: 2, undoKeepsPress: true))
        ..add((channel: 2, undoKeepsPress: false)),
      expect: () => const [
        TrackLooperNotice(
          serial: 1,
          kind: TrackNoticeKind.autoLoopDetected,
          channel: 2,
        ),
        TrackLooperNotice(
          serial: 2,
          kind: TrackNoticeKind.autoLoopDetectedNoUndo,
          channel: 2,
        ),
      ],
    );

    group('a damaged signal on an output', () {
      late LooperNoticesCubit cubit;

      void run(void Function(FakeAsync async, List<LooperNotice?> said) body) =>
          fakeAsync((async) {
            cubit = build();
            final said = <LooperNotice?>[];
            cubit.stream.listen(said.add);
            body(async, said);
            unawaited(cubit.close());
            async.flushMicrotasks();
            expect(async.pendingTimers, isEmpty);
          });

      void fault(FakeAsync async, List<int> outputs, Duration then) {
        faults.add(outputs);
        async.elapse(then);
      }

      test('is said once while the source stays bad', () {
        run((async, said) {
          for (var i = 0; i < 600; i++) {
            fault(async, [0], const Duration(milliseconds: 100));
          }
          expect(said, const [
            OutputFaultNotice(serial: 1, outputs: [0]),
          ]);
        });
      });

      test('is said once while it comes and goes, and again after thirty '
          'clean seconds', () {
        run((async, said) {
          fault(async, [0], const Duration(seconds: 29));
          fault(async, [0], const Duration(seconds: 29));
          expect(said, hasLength(1));
          async.elapse(const Duration(seconds: 1));
          fault(async, [0], Duration.zero);
          expect(said, hasLength(2));
        });
      });

      test('names several outputs in one notice', () {
        run((async, said) {
          fault(async, [0, 2], Duration.zero);
          expect(said, const [
            OutputFaultNotice(serial: 1, outputs: [0, 2]),
          ]);
        });
      });

      test('ends its run with the device: the next fault names only its own '
          'output', () {
        run((async, said) {
          fault(async, [1], const Duration(seconds: 1));
          cubit.endOutputFaultRuns();
          fault(async, [0], Duration.zero);
          expect(said, const [
            OutputFaultNotice(serial: 1, outputs: [1]),
            OutputFaultNotice(serial: 2, outputs: [0]),
          ]);
        });
      });

      test('is said again, naming both, when another output joins', () {
        run((async, said) {
          fault(async, [2], const Duration(seconds: 1));
          fault(async, [0], const Duration(seconds: 1));
          fault(async, [0, 2], Duration.zero);
          expect(said, const [
            OutputFaultNotice(serial: 1, outputs: [2]),
            OutputFaultNotice(serial: 2, outputs: [0, 2]),
          ]);
        });
      });
    });

    test('close stops following the looper', () async {
      final cubit = build();
      await cubit.close();
      expect(recoveries.hasListener, isFalse);
      expect(snaps.hasListener, isFalse);
      expect(faults.hasListener, isFalse);
      expect(
        tracks.values.any((controller) => controller.hasListener),
        isFalse,
      );
    });
  });
}
