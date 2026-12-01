import 'dart:async';
import 'dart:typed_data';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/visualizer/cubit/readout_screen_cubit.dart';

class _MockRepository extends Mock implements ReadoutScreenRepository;

void main() {
  late _MockRepository repository;
  late StreamController<bool> visibility;
  late StreamController<WaveformFrame> frames;
  late StreamController<PerformanceReadout> readouts;
  late StreamController<ReadoutCalibration?> calibrations;
  late StreamController<ReadoutRefusal> refusals;
  final blank = ReadoutScreenState(frame: emptyWaveformFrame);

  setUpAll(() {
    registerFallbackValue((x: 0.0, y: 0.0));
    registerFallbackValue(const TempoTap());
  });

  setUp(() {
    repository = _MockRepository();
    visibility = StreamController.broadcast(sync: true);
    frames = StreamController.broadcast(sync: true);
    readouts = StreamController.broadcast(sync: true);
    calibrations = StreamController.broadcast(sync: true);
    refusals = StreamController.broadcast(sync: true);
    when(() => repository.visibility).thenAnswer((_) => visibility.stream);
    when(() => repository.frames).thenAnswer((_) => frames.stream);
    when(() => repository.readouts).thenAnswer((_) => readouts.stream);
    when(() => repository.calibrations).thenAnswer((_) => calibrations.stream);
    when(() => repository.refusals).thenAnswer((_) => refusals.stream);
    when(() => repository.visible).thenReturn(false);
    when(() => repository.frame).thenReturn(emptyWaveformFrame);
    when(() => repository.readout).thenReturn(const PerformanceReadout());
    when(() => repository.calibration).thenReturn(null);
  });

  ReadoutScreenCubit build() => ReadoutScreenCubit(repository: repository);

  group(ReadoutScreenCubit, () {
    test('starts blank, hidden and uncalibrated', () async {
      final cubit = build();
      expect(cubit.state.visible, isFalse);
      expect(cubit.state.frame.samples, isEmpty);
      expect(cubit.state.readout, const PerformanceReadout());
      expect(cubit.state.calibration, isNull);
      await cubit.close();
    });

    final frame = (
      samples: Float32List.fromList([0.5]),
      progress: 0.25,
      selectedTrack: 'Drums',
    );

    test('starts from a show, readout, frame and calibration the main screen '
        'sent before it subscribed', () async {
      when(() => repository.visible).thenReturn(true);
      when(() => repository.frame).thenReturn(frame);
      when(() => repository.readout)
          .thenReturn(const PerformanceReadout(tsNum: 7));
      when(() => repository.calibration)
          .thenReturn((target: (x: 0.5, y: 0.5), label: '1 of 5'));

      final cubit = build();

      expect(
        cubit.state,
        ReadoutScreenState(
          visible: true,
          frame: frame,
          readout: const PerformanceReadout(tsNum: 7),
          calibration: (target: (x: 0.5, y: 0.5), label: '1 of 5'),
        ),
      );
      await cubit.close();
    });

    blocTest<ReadoutScreenCubit, ReadoutScreenState>(
      'follows what the main screen sends',
      build: build,
      act: (_) {
        visibility.add(true);
        frames.add(frame);
        readouts.add(const PerformanceReadout(tsNum: 7));
        calibrations
          ..add((target: (x: 0.5, y: 0.5), label: '1 of 5'))
          ..add(null);
      },
      expect: () {
        final shown = blank.copyWith(visible: true);
        final framed = shown.copyWith(frame: frame);
        final read = framed.copyWith(
          readout: const PerformanceReadout(tsNum: 7),
        );
        return [
          shown,
          framed,
          read,
          read.copyWith(
            calibration: () => (target: (x: 0.5, y: 0.5), label: '1 of 5'),
          ),
          read,
        ];
      },
    );

    blocTest<ReadoutScreenCubit, ReadoutScreenState>(
      'counts each refusal, the same one twice included',
      build: build,
      act: (_) => refusals
        ..add(ReadoutRefusal.tempoClearLocked)
        ..add(ReadoutRefusal.tempoClearLocked),
      expect: () => [
        blank.copyWith(refusals: 1, refusal: ReadoutRefusal.tempoClearLocked),
        blank.copyWith(refusals: 2, refusal: ReadoutRefusal.tempoClearLocked),
      ],
    );

    test('sends touches, commands and calibration taps back', () async {
      when(() => repository.sendActivity()).thenReturn(null);
      when(() => repository.sendCommand(any())).thenReturn(null);
      when(() => repository.sendCalibrationTap(any())).thenReturn(null);
      final cubit = build()
        ..activity()
        ..command(const LengthSet(8))
        ..calibrationTap((x: 0.25, y: 0.75));
      verify(() => repository.sendActivity()).called(1);
      verify(() => repository.sendCommand(const LengthSet(8))).called(1);
      verify(() => repository.sendCalibrationTap((x: 0.25, y: 0.75))).called(1);
      await cubit.close();
    });

    test('close stops following the repository', () async {
      await build().close();
      expect(visibility.hasListener, isFalse);
      expect(frames.hasListener, isFalse);
      expect(readouts.hasListener, isFalse);
      expect(calibrations.hasListener, isFalse);
      expect(refusals.hasListener, isFalse);
    });
  });
}
