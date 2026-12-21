import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno/looper/cubit/stage_lock_cubit.dart';

void main() {
  group(StageLockCubit, () {
    test('starts unlocked', () {
      expect(StageLockCubit().state, const StageLockState());
    });

    blocTest<StageLockCubit, StageLockState>(
      'lock locks',
      build: StageLockCubit.new,
      act: (cubit) => cubit.lock(),
      expect: () => const [StageLockState(locked: true)],
    );

    blocTest<StageLockCubit, StageLockState>(
      'unlock unlocks',
      build: StageLockCubit.new,
      seed: () => const StageLockState(locked: true, hint: true),
      act: (cubit) => cubit.unlock(),
      expect: () => const [StageLockState()],
    );

    blocTest<StageLockCubit, StageLockState>(
      'a touch while unlocked shows nothing',
      build: StageLockCubit.new,
      act: (cubit) => cubit.touched(),
      expect: () => const <StageLockState>[],
    );

    test('a touch while locked shows the hint for two seconds', () {
      fakeAsync((async) {
        final cubit = StageLockCubit()
          ..lock()
          ..touched();
        async.flushMicrotasks();
        expect(cubit.state, const StageLockState(locked: true, hint: true));
        async.elapse(const Duration(milliseconds: 1900));
        expect(cubit.state.hint, isTrue);
        // A second touch starts the two seconds again.
        cubit.touched();
        async.elapse(const Duration(milliseconds: 1900));
        expect(cubit.state.hint, isTrue);
        async.elapse(const Duration(milliseconds: 200));
        expect(cubit.state, const StageLockState(locked: true));
        unawaited(cubit.close());
        async.flushMicrotasks();
      });
    });

    test('unlocking drops a pending hint', () {
      fakeAsync((async) {
        final cubit = StageLockCubit()
          ..lock()
          ..touched()
          ..unlock();
        async.elapse(StageLockCubit.hintTime);
        expect(cubit.state, const StageLockState());
        unawaited(cubit.close());
        async.flushMicrotasks();
      });
    });
  });
}
