import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/looper/cubit/looper_notices_cubit.dart';
import 'package:segno_engine/segno_engine.dart' show EngineResult;

class _MockLooper extends Mock implements LooperRepository;

void main() {
  late _MockLooper looper;
  late StreamController<RecoveryRefusal> recoveries;
  late Map<TrackNoticeKind, StreamController<int>> tracks;

  setUp(() {
    looper = _MockLooper();
    recoveries = StreamController<RecoveryRefusal>.broadcast();
    tracks = {
      for (final kind in TrackNoticeKind.values)
        kind: StreamController<int>.broadcast(),
    };
    when(() => looper.recoveryRefusals).thenAnswer((_) => recoveries.stream);
    when(() => looper.recordingInputRequired)
        .thenAnswer((_) => tracks[TrackNoticeKind.inputRequired]!.stream);
    when(() => looper.recordRefusals)
        .thenAnswer((_) => tracks[TrackNoticeKind.recordRefused]!.stream);
    when(() => looper.overdubRefusals)
        .thenAnswer((_) => tracks[TrackNoticeKind.overdubRefused]!.stream);
    when(() => looper.fxTakePrinted)
        .thenAnswer((_) => tracks[TrackNoticeKind.fxTakePrinted]!.stream);
    when(
      () => looper.lengthHistoryRefusals,
    ).thenAnswer((_) => tracks[TrackNoticeKind.lengthHistoryRefused]!.stream);
  });

  tearDown(() async {
    await recoveries.close();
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

    for (final kind in TrackNoticeKind.values) {
      blocTest<LooperNoticesCubit, LooperNotice?>(
        'says ${kind.name} on its track',
        build: build,
        act: (_) => tracks[kind]!.add(3),
        expect: () => [TrackLooperNotice(serial: 1, kind: kind, channel: 3)],
      );
    }

    test('close stops following the looper', () async {
      final cubit = build();
      await cubit.close();
      expect(recoveries.hasListener, isFalse);
      expect(
        tracks.values.any((controller) => controller.hasListener),
        isFalse,
      );
    });
  });
}
