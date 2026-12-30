import 'package:bloc_test/bloc_test.dart';
import 'package:companion/takes/cubit/trim_cubit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:takes_repository/takes_repository.dart';

import '../scripted_takes.dart';

/// Of the takes of `scripted_takes.dart`.
const _rate = 48000;
const int _frames = _rate * 130;

void main() {
  group(TrimCubit, () {
    late ScriptedTakes takes;

    setUp(() => takes = ScriptedTakes());

    TrimCubit build() => TrimCubit(takes: takes, takeId: 'a');

    TrimState left(int from, int to) => TrimState(
      stretch: TakeStretch(from: from, to: to),
      frames: _frames,
      sampleRate: _rate,
    );

    blocTest<TrimCubit, TrimState?>(
      'has nothing to trim while the take is only on the console',
      setUp: () => takes.keep([localTake('a', files: null, kept: true)]),
      build: build,
      expect: () => <TrimState?>[],
    );

    blocTest<TrimCubit, TrimState?>(
      'has all of a take that was never trimmed',
      setUp: () => takes.keep([localTake('a')]),
      build: build,
      expect: () => [left(0, _frames)],
    );

    blocTest<TrimCubit, TrimState?>(
      'moves an end under the finger, and keeps it when it lets go',
      setUp: () => takes.keep([localTake('a')]),
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        cubit
          ..turnStart(.1)
          ..turnStart(.2);
        expect(takes.calls, isEmpty);
        await cubit.release();
      },
      skip: 1,
      expect: () => [left(_rate * 13, _frames), left(_rate * 26, _frames)],
      verify: (_) => expect(takes.calls, ['setTrim a ${_rate * 26} $_frames']),
    );

    blocTest<TrimCubit, TrimState?>(
      'leaves at least a second at both ends',
      setUp: () => takes.keep([
        localTake(
          'a',
          trim: const TakeStretch(from: _rate * 10, to: _rate * 20),
        ),
      ]),
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        cubit.turnStart(1);
        await cubit.release();
        cubit.turnEnd(0);
      },
      skip: 1,
      expect: () => [left(_rate * 19, _rate * 20)],
    );

    blocTest<TrimCubit, TrimState?>(
      'does not let go of an end because something else changed',
      setUp: () => takes.keep([localTake('a')]),
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        cubit.turnEnd(.5);
        takes.keep([localTake('a', kept: true)]);
        await pumpEventQueue();
      },
      skip: 1,
      expect: () => [left(0, _frames ~/ 2)],
    );
  });
}
