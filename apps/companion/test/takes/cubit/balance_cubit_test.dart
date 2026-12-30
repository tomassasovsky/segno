import 'package:bloc_test/bloc_test.dart';
import 'package:companion/takes/cubit/balance_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:takes_repository/takes_repository.dart';

import '../../edit/scripted_edits.dart' show ScriptedEdits;
import '../drawn_files.dart';
import '../scripted_takes.dart';

void main() {
  group(BalanceCubit, () {
    late ScriptedTakes takes;
    late ScriptedEdits edits;

    setUp(() {
      takes = ScriptedTakes()
        ..keep([localTake('a', files: TakeFiles.everyTrack)]);
      edits = ScriptedEdits(take: drawnFiles(), pictureOf: drawnPicture);
    });

    BalanceCubit build() =>
        BalanceCubit(takes: takes, edits: edits, takeId: 'a');

    int count(String call) => takes.calls.where((made) => made == call).length;

    blocTest<BalanceCubit, BalanceState>(
      'has no tracks as long as only the mix is here',
      setUp: () => takes.keep([localTake('a')]),
      build: build,
      act: (_) => pumpEventQueue(),
      verify: (cubit) => expect(cubit.state, const BalanceState()),
    );

    blocTest<BalanceCubit, BalanceState>(
      'has each loop and each input, and a picture of them',
      build: build,
      act: (_) => pumpEventQueue(),
      verify: (cubit) {
        final BalanceState(:take, :pictures) = cubit.state;
        expect(take!.tracks.map((track) => track.name), [
          'Drums',
          'Bass',
          'Guitar',
          'Keys',
          'Shaker',
          'Claps',
          'Voice',
          'Lead',
        ]);
        expect(pictures, hasLength(8));
        expect(pictures!.first, hasLength(kPeakCount));
        // The drums come in with the second of thirteen loops.
        expect(pictures.first.take(kPeakCount ~/ 13), everyElement(0));
        expect(pictures.first[kPeakCount ~/ 13 + 1], greaterThan(0));
      },
    );

    blocTest<BalanceCubit, BalanceState>(
      'draws a take that has fewer peaks than the picture',
      setUp: () => edits = ScriptedEdits(
        take: drawnFiles(),
        pictureOf: (_, {required dry}) =>
            const EditPicture(framesPerPeak: 480, peaks: [20, 200]),
      ),
      build: build,
      act: (_) => pumpEventQueue(),
      verify: (cubit) {
        final picture = cubit.state.pictures!.first;
        expect(picture.first, 20);
        expect(picture[kPeakCount ~/ 2 - 1], 20);
        expect(picture[kPeakCount ~/ 2], 200);
        expect(picture.last, 200);
      },
    );

    blocTest<BalanceCubit, BalanceState>(
      'says that the files cannot be read',
      setUp: () => edits = ScriptedEdits(),
      build: build,
      act: (_) => pumpEventQueue(),
      verify: (cubit) => expect(cubit.state.isUnreadable, isTrue),
    );

    blocTest<BalanceCubit, BalanceState>(
      'makes a loop and an input louder or softer, each by its own id',
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        cubit
          ..turn(1, .5)
          ..turn(7, 2);
        await pumpEventQueue();
      },
      verify: (cubit) {
        const balance = TakeBalance(tracks: {1: .5}, inputs: {3: 2});
        expect(cubit.state.balance, balance);
        expect(cubit.state.gainOf(1), .5);
        expect(cubit.state.gainOf(7), 2);
        expect(cubit.state.gainOf(0), 1);
        expect(takes.balanceOf('a'), balance);
      },
    );

    blocTest<BalanceCubit, BalanceState>(
      'keeps the last of many quick changes, and not each of them',
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        for (var step = 1; step <= 100; step++) {
          cubit.turn(0, step / 200);
        }
        await pumpEventQueue();
      },
      verify: (_) {
        expect(takes.balanceOf('a').tracks, {0: .5});
        expect(count('setBalance a'), 2);
      },
    );

    blocTest<BalanceCubit, BalanceState>(
      'has the balance that was kept, and puts it back as it was played',
      setUp: () => takes.keep([
        localTake(
          'a',
          files: TakeFiles.everyTrack,
          balance: const TakeBalance(tracks: {2: .25}),
        ),
      ]),
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        expect(cubit.state.gainOf(2), .25);
        cubit.put(const TakeBalance());
        await pumpEventQueue();
      },
      verify: (cubit) {
        expect(cubit.state.gainOf(2), 1);
        expect(takes.balanceOf('a').isAsPlayed, isTrue);
      },
    );

    test('undoes also after the page is gone', () async {
      final cubit = build();
      await cubit.close();
      cubit.put(const TakeBalance(tracks: {0: .5}));
      await pumpEventQueue();
      expect(takes.balanceOf('a').tracks, {0: .5});
    });
  });
}
