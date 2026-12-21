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
  final blank = ReadoutScreenState(frame: emptyWaveformFrame);

  setUpAll(() {
    registerFallbackValue((x: 0.0, y: 0.0));
  });

  setUp(() {
    repository = _MockRepository();
    visibility = StreamController.broadcast(sync: true);
    frames = StreamController.broadcast(sync: true);
    readouts = StreamController.broadcast(sync: true);
    calibrations = StreamController.broadcast(sync: true);
    when(() => repository.visibility).thenAnswer((_) => visibility.stream);
    when(() => repository.frames).thenAnswer((_) => frames.stream);
    when(() => repository.readouts).thenAnswer((_) => readouts.stream);
    when(() => repository.calibrations).thenAnswer((_) => calibrations.stream);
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

    test('sends touches and calibration taps back', () async {
      when(() => repository.sendActivity()).thenReturn(null);
      when(() => repository.sendCalibrationTap(any())).thenReturn(null);
      final cubit = build()
        ..activity()
        ..calibrationTap((x: 0.25, y: 0.75));
      verify(() => repository.sendActivity()).called(1);
      verify(() => repository.sendCalibrationTap((x: 0.25, y: 0.75))).called(1);
      await cubit.close();
    });

    group('views', () {
      const views = ReadoutViews(
        shown: [
          ReadoutView.selectedTrack,
          ReadoutView.time,
          ReadoutView.song,
        ],
        startsOn: ReadoutView.time,
      );
      const plain = PerformanceReadout(views: views);
      const song = PerformanceReadout(views: views, song: true);

      test('starts on the chosen view', () async {
        when(() => repository.readout).thenReturn(plain);
        final cubit = build();
        expect(cubit.state.view, ReadoutView.time);
        await cubit.close();
      });

      blocTest<ReadoutScreenCubit, ReadoutScreenState>(
        'a swipe goes round the views that are on, skipping Song outside '
        'Song mode',
        setUp: () => when(() => repository.readout).thenReturn(plain),
        build: build,
        act: (cubit) => cubit
          ..swipe(1)
          ..swipe(1)
          ..swipe(-1),
        expect: () => [
          blank.copyWith(
            readout: plain,
            view: ReadoutView.selectedTrack,
            step: 1,
          ),
          blank.copyWith(readout: plain, view: ReadoutView.time, step: 1),
          blank.copyWith(
            readout: plain,
            view: ReadoutView.selectedTrack,
            step: -1,
          ),
        ],
      );

      blocTest<ReadoutScreenCubit, ReadoutScreenState>(
        'a swipe reaches Song in Song mode',
        setUp: () => when(() => repository.readout).thenReturn(song),
        build: build,
        act: (cubit) => cubit.swipe(1),
        expect: () => [
          blank.copyWith(readout: song, view: ReadoutView.song, step: 1),
        ],
      );

      blocTest<ReadoutScreenCubit, ReadoutScreenState>(
        'a swipe does nothing with one view on, or during a take-over',
        build: build,
        act: (cubit) {
          cubit.swipe(1);
          readouts.add(const PerformanceReadout(views: views, mode: 'tuner'));
          cubit.swipe(1);
        },
        expect: () => [
          blank.copyWith(
            readout: const PerformanceReadout(views: views, mode: 'tuner'),
            view: ReadoutView.time,
          ),
        ],
      );

      blocTest<ReadoutScreenCubit, ReadoutScreenState>(
        'goes back to the start view when a take-over ends',
        setUp: () => when(() => repository.readout).thenReturn(plain),
        build: build,
        act: (cubit) {
          cubit.swipe(1);
          readouts
            ..add(const PerformanceReadout(views: views, countInBeatsLeft: 2))
            ..add(plain);
        },
        expect: () => [
          blank.copyWith(
            readout: plain,
            view: ReadoutView.selectedTrack,
            step: 1,
          ),
          blank.copyWith(
            readout: const PerformanceReadout(
              views: views,
              countInBeatsLeft: 2,
            ),
            view: ReadoutView.selectedTrack,
            step: 1,
          ),
          blank.copyWith(readout: plain, view: ReadoutView.time),
        ],
      );

      blocTest<ReadoutScreenCubit, ReadoutScreenState>(
        'leaves Song when Song mode ends',
        setUp: () => when(() => repository.readout).thenReturn(song),
        build: build,
        act: (cubit) {
          cubit.swipe(1);
          readouts.add(plain);
        },
        expect: () => [
          blank.copyWith(readout: song, view: ReadoutView.song, step: 1),
          blank.copyWith(readout: plain, view: ReadoutView.time),
        ],
      );
    });

    test('close stops following the repository', () async {
      await build().close();
      expect(visibility.hasListener, isFalse);
      expect(frames.hasListener, isFalse);
      expect(readouts.hasListener, isFalse);
      expect(calibrations.hasListener, isFalse);
    });
  });
}
