import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/library/cubit/use_in_loop_cubit.dart';

import '../../helpers/use_in_loop_rig.dart';

void main() {
  group(UseInLoopCubit, () {
    late UseInLoopRig rig;

    UseInLoopCubit build({double seconds = 8.3}) => UseInLoopCubit(
      looper: rig.looper,
      file: TrackImportLength(
        sampleRate: 48000,
        frames: (48000 * seconds).round(),
      ),
    );

    Future<UseInLoopState> opened({double seconds = 8.3}) async {
      final cubit = build(seconds: seconds);
      await cubit.close();
      return cubit.state;
    }

    group('opens', () {
      test('on the first track and the file tempo over an empty rig', () async {
        rig = UseInLoopRig();

        final state = await opened();

        expect(state.track, 0);
        expect(state.timing, LoopTiming.fileTempo);
        expect(state.rigEmpty, isTrue);
        expect(state.ready, isFalse);
      });

      test('on no track and the file unchanged beside a loop', () async {
        rig = UseInLoopRig(taken: {0, 3}, bars: 4, bpm: 84);

        final state = await opened();

        expect(state.track, isNull);
        expect(state.timing, LoopTiming.unchanged);
        expect(state.loopBars, 4);
        expect(state.ready, isFalse);
      });

      test('on the loop tempo under an external MIDI clock', () async {
        rig = UseInLoopRig(bpm: 84)
          ..refuse = (timing) =>
              timing is AdaptTiming ? null : TrackImportRefusal.externalClock;

        final state = await opened();

        expect(state.timing, LoopTiming.adapt);
        expect(state.clockOwned, isTrue);
      });

      test('on the bars nearest 120 BPM, not confirmed', () async {
        rig = UseInLoopRig();

        final state = await opened();
        final short = await opened(seconds: 0.3);

        expect(state.bars, 4);
        expect(state.confirmed, isFalse);
        expect(state.fileBpm, closeTo(115.7, 0.05));
        expect(short.bars, 1);
      });
    });

    blocTest<UseInLoopCubit, UseInLoopState>(
      'chooseTrack takes an empty track and leaves one with audio',
      setUp: () => rig = UseInLoopRig(taken: {0}, bars: 4, bpm: 84),
      build: build,
      act: (cubit) => cubit
        ..chooseTrack(0)
        ..chooseTrack(1),
      expect: () => [
        isA<UseInLoopState>()
            .having((s) => s.track, 'track', 1)
            .having((s) => s.ready, 'ready', isTrue),
      ],
    );

    blocTest<UseInLoopCubit, UseInLoopState>(
      'the chosen track is let go once it gets audio',
      setUp: () => rig = UseInLoopRig(),
      build: build,
      act: (_) => rig.looperState = UseInLoopRig.state(taken: {0}),
      wait: const Duration(milliseconds: 150),
      verify: (cubit) => expect(cubit.state.track, isNull),
    );

    blocTest<UseInLoopCubit, UseInLoopState>(
      'a step takes the confirmation back',
      setUp: () => rig = UseInLoopRig(),
      build: build,
      act: (cubit) => cubit
        ..confirmBars()
        ..stepBars(1),
      expect: () => [
        isA<UseInLoopState>()
            .having((s) => s.confirmed, 'confirmed', isTrue)
            .having((s) => s.ready, 'ready', isTrue)
            .having(
              (s) => s.importTiming,
              'importTiming',
              const FileTempoTiming(bars: 4),
            ),
        isA<UseInLoopState>()
            .having((s) => s.bars, 'bars', 5)
            .having((s) => s.confirmed, 'confirmed', isFalse)
            .having((s) => s.ready, 'ready', isFalse),
      ],
    );

    blocTest<UseInLoopCubit, UseInLoopState>(
      'stepBars stops at one bar',
      setUp: () => rig = UseInLoopRig(),
      build: () => build(seconds: 2),
      act: (cubit) => cubit.stepBars(-1),
      expect: () => const <UseInLoopState>[],
    );

    group('a timing the rig refuses', () {
      blocTest<UseInLoopCubit, UseInLoopState>(
        'cannot be chosen, and gives its reason',
        setUp: () =>
            rig = UseInLoopRig()
              ..refuse = (timing) =>
                  timing is AdaptTiming ? TrackImportRefusal.noTempo : null,
        build: build,
        act: (cubit) => cubit.chooseTiming(LoopTiming.adapt),
        expect: () => const <UseInLoopState>[],
        verify: (cubit) => expect(
          cubit.state.reasonOf(LoopTiming.adapt),
          TrackImportRefusal.noTempo,
        ),
      );

      blocTest<UseInLoopCubit, UseInLoopState>(
        'for its bar count can be chosen, and gives its reason then',
        setUp: () =>
            rig = UseInLoopRig(taken: {0}, bars: 4, bpm: 84)
              ..refuse = (timing) =>
                  timing is AdaptTiming ? TrackImportRefusal.tooFar : null,
        build: build,
        act: (cubit) {
          expect(cubit.state.reasonOf(LoopTiming.adapt), isNull);
          cubit
            ..chooseTrack(1)
            ..chooseTiming(LoopTiming.adapt)
            ..confirmBars();
        },
        verify: (cubit) {
          expect(cubit.state.timing, LoopTiming.adapt);
          expect(
            cubit.state.reasonOf(LoopTiming.adapt),
            TrackImportRefusal.tooFar,
          );
          expect(cubit.state.ready, isFalse);
        },
      );

      test('stays chosen when it was the one to open on', () async {
        rig = UseInLoopRig(taken: {0}, bars: 4, bpm: 84)
          ..refuse = (timing) => timing is UnchangedTiming
              ? TrackImportRefusal.longerThanLoop
              : null;

        final state = await opened();

        expect(state.timing, LoopTiming.unchanged);
        expect(state.fitsInBars, 4);
      });

      test('for its length offers the bars of four loops in Sync', () async {
        rig = UseInLoopRig(taken: {0}, bars: 2, bpm: 84, mode: LooperMode.sync)
          ..refuse = (timing) => timing is UnchangedTiming
              ? TrackImportRefusal.longerThanLoop
              : null;

        expect((await opened()).fitsInBars, 8);
      });

      test('for its length offers no bars when stretching it to them is too '
          'far', () async {
        rig = UseInLoopRig(taken: {0}, bars: 4, bpm: 84)
          ..refuse = (timing) => timing is UnchangedTiming
              ? TrackImportRefusal.longerThanLoop
              : TrackImportRefusal.tooFar;

        expect((await opened()).fitsInBars, isNull);
      });
    });

    test(
      'a file over the maximum loop length cannot be timed at all',
      () async {
        rig = UseInLoopRig(taken: {0}, bars: 4, bpm: 84);

        final state = await opened(seconds: 83);

        for (final timing in LoopTiming.values) {
          expect(state.reasonOf(timing), TrackImportRefusal.overMaximum);
          expect(state.choosable(timing), isFalse);
        }
      },
    );

    test('reads the rig no more once it is closed', () async {
      rig = UseInLoopRig();
      await build().close();
      clearInteractions(rig.looper);

      await Future<void>.delayed(const Duration(milliseconds: 150));

      verifyNever(() => rig.looper.lastState);
    });
  });
}
