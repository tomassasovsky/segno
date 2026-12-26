import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/settings/touch_calibration/cubit/touch_calibration_support_cubit.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';

import '../../../helpers/test_log.dart';

class _MockCalibration extends Mock implements TouchCalibrationRepository;

void main() {
  late _MockCalibration calibration;
  late RecordingLog log;

  setUp(() {
    calibration = _MockCalibration();
    log = RecordingLog();
  });

  TouchCalibrationSupportCubit build() =>
      TouchCalibrationSupportCubit(log: log.sink, calibration: calibration);

  group('TouchCalibrationSupportCubit', () {
    test('is checking before it asks', () {
      expect(build().state, TouchCalibrationSupport.checking);
    });

    blocTest<TouchCalibrationSupportCubit, TouchCalibrationSupport>(
      'load reports a console that can calibrate',
      setUp: () => when(calibration.isSupported).thenAnswer((_) async => true),
      build: build,
      act: (cubit) => cubit.load(),
      expect: () => [TouchCalibrationSupport.supported],
    );

    blocTest<TouchCalibrationSupportCubit, TouchCalibrationSupport>(
      'load reports a console that cannot calibrate',
      setUp: () => when(calibration.isSupported).thenAnswer((_) async => false),
      build: build,
      act: (cubit) => cubit.load(),
      expect: () => [TouchCalibrationSupport.unsupported],
    );

    blocTest<TouchCalibrationSupportCubit, TouchCalibrationSupport>(
      'a question that fails says so, and nothing escapes',
      setUp: () =>
          when(calibration.isSupported)
              .thenAnswer((_) async => throw StateError('no helper')),
      build: build,
      act: (cubit) async {
        cubit.load();
        await pumpEventQueue();
      },
      expect: () => [TouchCalibrationSupport.failed],
      verify: (_) {
        expect(log.lines, ['E touch calibration support check failed']);
        expect(log.errors.single, isA<StateError>());
      },
    );

    test('an answer after close is dropped', () async {
      final answer = Completer<bool>();
      when(calibration.isSupported).thenAnswer((_) => answer.future);
      final cubit = build()..load();
      await cubit.close();
      answer.complete(true);
      await pumpEventQueue();
      expect(cubit.state, TouchCalibrationSupport.checking);
    });
  });
}
