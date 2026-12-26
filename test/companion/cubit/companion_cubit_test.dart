import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/companion/cubit/companion_cubit.dart';

import '../helpers/fake_companion_server.dart';

class _MockRepository extends Mock implements CompanionRepository;

void main() {
  group(CompanionCubit, () {
    late _MockRepository repository;
    late StreamController<CompanionState> states;
    late CompanionState current;
    late int now;

    final tablet = pairedDevice('a', name: 'Tablet');
    final phone = pairedDevice('b', name: 'Phone');

    /// The repository's next state.
    void become(CompanionState state) {
      current = state;
      states.add(state);
    }

    CompanionCubit build() =>
        CompanionCubit(repository: repository, now: () => now);

    setUp(() {
      now = 0;
      repository = _MockRepository();
      states = StreamController.broadcast(sync: true);
      current = const CompanionState();
      when(() => repository.state).thenAnswer((_) => current);
      when(() => repository.states).thenAnswer((_) => states.stream);
      when(() => repository.setEnabled(enabled: any(named: 'enabled')))
          .thenAnswer((_) async {});
      when(() => repository.forget(any())).thenAnswer((_) async {});
    });

    tearDown(() => states.close());

    blocTest<CompanionCubit, CompanionPageState>(
      'turns the server on and forgets a device through the repository',
      build: build,
      act: (cubit) async {
        await cubit.setEnabled(enabled: true);
        await cubit.forget('a');
      },
      verify: (_) {
        verify(() => repository.setEnabled(enabled: true)).called(1);
        verify(() => repository.forget('a')).called(1);
      },
    );

    blocTest<CompanionCubit, CompanionPageState>(
      'shows a code only while the page is open',
      build: build,
      act: (cubit) {
        verifyNever(() => repository.openPairing());
        cubit.pageOpened();
        verify(() => repository.openPairing()).called(1);
        cubit.pageClosed();
      },
      verify: (_) => verify(() => repository.closePairing()).called(1),
    );

    blocTest<CompanionCubit, CompanionPageState>(
      'ends the code when it closes with the page still open',
      build: build,
      act: (cubit) => cubit.pageOpened(),
      tearDown: () => verify(() => repository.closePairing()).called(1),
    );

    blocTest<CompanionCubit, CompanionPageState>(
      'keeps what it showed once the page is closed',
      build: build,
      act: (cubit) {
        cubit
          ..pageOpened()
          ..pageClosed();
        become(const CompanionState(status: CompanionStatus.on));
      },
      expect: () => [const CompanionPageState(companion: CompanionState())],
    );

    blocTest<CompanionCubit, CompanionPageState>(
      'names the device that came last, until it leaves',
      build: build,
      setUp: () => current = CompanionState(
        status: CompanionStatus.on,
        devices: [tablet],
        connected: const {'a'},
      ),
      act: (cubit) {
        cubit.pageOpened();
        for (final connected in const [
          {'a', 'b'},
          {'b'},
          <String>{},
        ]) {
          become(
            CompanionState(
              status: CompanionStatus.on,
              devices: [tablet, phone],
              connected: connected,
            ),
          );
        }
      },
      expect: () => [
        // It was here before the page.
        isA<CompanionPageState>().having((s) => s.arrived, 'arrived', isNull),
        isA<CompanionPageState>().having((s) => s.arrived, 'arrived', phone),
        isA<CompanionPageState>().having((s) => s.arrived, 'arrived', phone),
        isA<CompanionPageState>().having((s) => s.arrived, 'arrived', isNull),
      ],
    );

    test('counts the seconds that the code still holds', () {
      fakeAsync((async) {
        current = const CompanionState(
          status: CompanionStatus.on,
          code: '482193',
          codeEndsAt: 2500000,
        );
        final cubit = build()..pageOpened();
        expect(cubit.state.codeTimeLeft, const Duration(seconds: 3));

        now = 1000000;
        async.elapse(const Duration(seconds: 1));
        expect(cubit.state.codeTimeLeft, const Duration(seconds: 2));

        now = 3000000;
        async.elapse(const Duration(seconds: 1));
        expect(cubit.state.codeTimeLeft, Duration.zero);

        unawaited(cubit.close());
        async.flushMicrotasks();
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('finds the address of a network that came while it was open', () {
      fakeAsync((async) {
        final cubit = build()..pageOpened();
        when(() => repository.openPairing()).thenAnswer(
          (_) => current = const CompanionState(
            status: CompanionStatus.on,
            addresses: ['10.0.0.4'],
          ),
        );
        async.elapse(const Duration(seconds: 1));

        expect(cubit.state.companion.addresses, ['10.0.0.4']);
        unawaited(cubit.close());
      });
    });
  });
}
