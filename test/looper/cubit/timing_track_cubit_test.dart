import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/looper/cubit/timing_track_cubit.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

void main() {
  late _MockLooperRepository repository;

  setUp(() {
    repository = _MockLooperRepository();
    when(() => repository.timingTrackGate(channel: 0))
        .thenReturn(LooperModeGate.open);
    when(() => repository.timingTrackGate(channel: 2))
        .thenReturn(LooperModeGate.spans);
  });

  TimingTrackCubit build() => TimingTrackCubit(repository: repository);

  blocTest<TimingTrackCubit, TimingTrackState>(
    'measure asks about the recorded tracks only',
    build: build,
    act: (cubit) => cubit.measure(
      const LooperState(
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 100),
          Track(channel: 1),
          Track(channel: 2, state: TrackState.stopped, lengthFrames: 700),
        ],
      ),
    ),
    expect: () => const [
      TimingTrackState(
        gates: {0: LooperModeGate.open, 2: LooperModeGate.spans},
      ),
    ],
    verify: (_) => verifyNever(() => repository.timingTrackGate(channel: 1)),
  );

  blocTest<TimingTrackCubit, TimingTrackState>(
    'use moves the timing and says nothing when it is accepted',
    setUp: () =>
        when(() => repository.crownPrimary(channel: 2))
            .thenReturn(EngineResult.ok),
    build: build,
    act: (cubit) => cubit.use(2),
    expect: () => const <TimingTrackState>[],
    verify: (_) => verify(() => repository.crownPrimary(channel: 2)).called(1),
  );

  blocTest<TimingTrackCubit, TimingTrackState>(
    'each refusal is a new one',
    setUp: () =>
        when(() => repository.crownPrimary(channel: 2))
            .thenReturn(EngineResult.invalid),
    build: build,
    act: (cubit) => cubit
      ..use(2)
      ..use(2),
    expect: () => const [
      TimingTrackState(refused: 1),
      TimingTrackState(refused: 2),
    ],
  );
}
