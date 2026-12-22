import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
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

  setUp(() {
    looper = _MockLooper();
    recoveries = StreamController<RecoveryRefusal>.broadcast();
    tracks = {
      for (final kind in trackKinds) kind: StreamController<int>.broadcast(),
    };
    when(() => looper.recoveryRefusals).thenAnswer((_) => recoveries.stream);
    when(() => looper.recordingInputRequired)
        .thenAnswer((_) => tracks[TrackNoticeKind.inputRequired]!.stream);
    when(() => looper.recordRefusals)
        .thenAnswer((_) => tracks[TrackNoticeKind.recordRefused]!.stream);
    when(() => looper.overdubRefusals)
        .thenAnswer((_) => tracks[TrackNoticeKind.overdubRefused]!.stream);
    when(() => looper.speedRecordRefusals)
        .thenAnswer((_) => tracks[TrackNoticeKind.speedRecordRefused]!.stream);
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

    test('close stops following the looper', () async {
      final cubit = build();
      await cubit.close();
      expect(recoveries.hasListener, isFalse);
      expect(snaps.hasListener, isFalse);
      expect(
        tracks.values.any((controller) => controller.hasListener),
        isFalse,
      );
    });
  });
}
