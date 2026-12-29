import 'package:bloc_test/bloc_test.dart';
import 'package:companion/takes/takes.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:takes_repository/takes_repository.dart';

import '../scripted_takes.dart';

class _MockEditRepository extends Mock implements EditRepository;

void main() {
  group(TakesCubit, () {
    late TakesConsole console;
    late ScriptedTakes takes;
    late EditRepository edits;

    setUp(() {
      console = TakesConsole([
        item('new', at: DateTime.utc(2026, 12, 22)),
        item('old', at: DateTime.utc(2026, 12, 6)),
      ]);
      takes = ScriptedTakes();
      edits = _MockEditRepository();
      when(() => edits.hasEdit(any())).thenAnswer((_) async => false);
    });

    TakesCubit build() =>
        TakesCubit(console: console, takes: takes, edits: edits);

    List<String> ids(TakesCubit cubit) => [
      for (final take in cubit.state.listed) take.id,
    ];

    Take of(TakesCubit cubit, String id) =>
        cubit.state.takes.firstWhere((take) => take.id == id);

    blocTest(
      'puts a take that is only on this device among those of the console',
      setUp: () => takes.keep([
        localTake('mine', at: DateTime.utc(2026, 12, 12)),
        localTake('undated'),
      ]),
      build: build,
      act: (_) => pumpEventQueue(),
      verify: (cubit) {
        expect(ids(cubit), ['new', 'mine', 'old', 'undated']);
        expect(of(cubit, 'mine').isOnlyHere, isTrue);
        expect(of(cubit, 'mine').stems, isNull);
        expect(of(cubit, 'new').isOnlyHere, isFalse);
      },
    );

    blocTest(
      'has the name of the console, and the trim, balance and star of this '
      'device',
      setUp: () => takes.keep([
        localTake(
          'new',
          trim: const TakeStretch(from: 48000 * 10, to: 48000 * 70),
          balance: const TakeBalance(tracks: {1: .5}),
          kept: true,
        ),
      ]),
      build: build,
      act: (_) => pumpEventQueue(),
      verify: (cubit) {
        final take = of(cubit, 'new');
        expect(take.name, 'Take new');
        expect(take.length, const Duration(seconds: 130));
        expect(take.trimStart, const Duration(seconds: 10));
        expect(take.heardLength, const Duration(minutes: 1));
        expect(take.isBalanced, isTrue);
        expect(take.isKept, isTrue);
      },
    );

    blocTest(
      'leaves out a star whose take nobody has',
      setUp: () => takes.keep([localTake('lost', files: null, kept: true)]),
      build: build,
      act: (_) => pumpEventQueue(),
      verify: (cubit) => expect(ids(cubit), ['new', 'old']),
    );

    blocTest(
      'shows only the takes with a star, and all of them again',
      setUp: () => takes.keep([localTake('old', files: null, kept: true)]),
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        cubit.toggleOnlyKept();
        expect(ids(cubit), ['old']);
        cubit.toggleOnlyKept();
      },
      verify: (cubit) => expect(ids(cubit), ['new', 'old']),
    );

    blocTest(
      'gives a star and takes it away',
      setUp: () => takes.keep([localTake('old', files: null, kept: true)]),
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        cubit
          ..toggleKept(of(cubit, 'new'))
          ..toggleKept(of(cubit, 'old'));
      },
      verify: (_) =>
          expect(takes.calls, ['setKept new true', 'setKept old false']),
    );

    blocTest(
      'says when the console deletes the open take, and still has its name',
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        cubit.open(of(cubit, 'new'));
        expect(cubit.state.isOpenGone, isFalse);
        console.list([item('old')]);
        await pumpEventQueue();
      },
      verify: (cubit) {
        expect(cubit.state.isOpenGone, isTrue);
        expect(cubit.state.open?.name, 'Take new');
      },
    );

    blocTest(
      'keeps an open take that the console deletes when it is on this device',
      setUp: () => takes.keep([localTake('new')]),
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        cubit.open(of(cubit, 'new'));
        console.list([item('old')]);
        await pumpEventQueue();
      },
      verify: (cubit) {
        expect(cubit.state.isOpenGone, isFalse);
        expect(cubit.state.open?.isOnlyHere, isTrue);
      },
    );

    blocTest(
      'does not say that a take is deleted before the console told its takes',
      setUp: () {
        console = TakesConsole()..link(ConsoleLinkStatus.lost);
        takes.keep([localTake('mine')]);
      },
      build: build,
      act: (_) => pumpEventQueue(),
      verify: (cubit) {
        expect(of(cubit, 'mine').isOnlyHere, isFalse);
        expect(cubit.state.isTold, isFalse);
        expect(cubit.state.link, ConsoleLinkStatus.lost);
      },
    );

    blocTest(
      'follows the open take as its tracks get ready, until the player goes '
      'back',
      setUp: () => console.list([item('new', stems: StemsStatus.coming)]),
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        cubit.open(of(cubit, 'new'));
        console.list([item('new')]);
        await pumpEventQueue();
        expect(cubit.state.open?.stems, StemsStatus.ready);
        cubit.back();
      },
      verify: (cubit) => expect(cubit.state.open, isNull),
    );

    blocTest(
      'reads anew which takes have an edit, and asks only for those that can',
      setUp: () => takes.keep([
        localTake('new', files: TakeFiles.everyTrack),
        localTake('old'),
      ]),
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        expect(of(cubit, 'new').isEdited, isFalse);
        when(() => edits.hasEdit('new')).thenAnswer((_) async => true);
        await cubit.refresh();
      },
      verify: (cubit) {
        expect(of(cubit, 'new').isEdited, isTrue);
        verifyNever(() => edits.hasEdit('old'));
      },
    );

    blocTest(
      'does not read the edits again when a fader moves',
      setUp: () => takes.keep([localTake('new', files: TakeFiles.everyTrack)]),
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        await takes.setBalance('new', const TakeBalance(tracks: {1: .5}));
        await pumpEventQueue();
      },
      verify: (cubit) {
        expect(of(cubit, 'new').isBalanced, isTrue);
        verify(() => edits.hasEdit('new')).called(1);
      },
    );
  });
}
