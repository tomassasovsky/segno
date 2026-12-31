import 'package:companion/edit/pedals/pedal_changes.dart';
import 'package:companion/edit/pedals/track_boards.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:takes_repository/takes_repository.dart';

import '../drawn_edit.dart';
import '../drawn_pedals.dart';

void main() {
  group('TrackBoards', () {
    final known = KnownPedals(taken: drawnBoards);
    final edit = drawnEdit();
    final chorus = slotOf(guitar, 'Chorus');
    final delay = slotOf(guitar, 'Delay');
    final own = known.chainsOf(edit.tracks[guitar])!;

    EditTrack withPedals(PedalChains chains) =>
        edit.setPedals(guitar, chains).tracks[guitar];

    List<String> slotsOf(TakeBoard board) => [
      for (final run in board.board.runs)
        for (final pedal in run.pedals) pedal.slot,
    ];

    test('has nothing before the console said it', () {
      const nothing = KnownPedals();
      expect(nothing.chainsOf(edit.tracks[guitar]), isNull);
      expect(nothing.boardOf(edit.tracks[guitar]), isNull);
      expect(nothing.isChanged(edit.tracks[guitar]), isFalse);
    });

    test('has the board of the take for a track nobody changed', () {
      expect(own, {
        'track:$guitar': [EditPedal(chorus), EditPedal(delay)],
      });
      expect(known.isChanged(edit.tracks[guitar]), isFalse);
      expect(known.boardOf(edit.tracks[guitar]), drawnBoards['track:$guitar']);
    });

    test('has it too for the pedals of the take put back by hand', () {
      final track = withPedals(own);
      expect(known.isChanged(track), isFalse);
      expect(known.boardOf(track), drawnBoards['track:$guitar']);
    });

    test('shows a change before the console answers', () {
      final track = withPedals(
        own.turned(chorus, 2, .9).switched(delay, on: false).moved(delay, (
          chain: 'track:$guitar',
          index: 0,
        )),
      );
      expect(known.isChanged(track), isTrue);
      final board = known.boardOf(track)!;
      expect(slotsOf(board), [delay, chorus]);
      expect(
        board.knobs.pedals[chorus]!.values[2],
        // Its words come with the answer.
        const KnobValue(.9, '50%'),
      );
      // The switch of the player counts for the whole track, not the foot.
      expect(board.presses, isEmpty);
      expect(board.isOnAt(4 * round, delay), isFalse);
    });

    test('shows a pedal that was just added with the name of its look', () {
      final board = known.boardOf(
        withPedals(own.added('Reverb', (chain: 'track:$guitar', index: 2))),
      )!;
      final added = board.board.runs.single.pedals.last;
      expect((added.look, added.name), ('Reverb', 'Reverb'));
      expect(added.controls, isEmpty);
      expect(board.knobs.pedals[added.slot]!.on, isTrue);
    });

    test('has what the console answered for just these pedals', () {
      final chains = own.turned(chorus, 2, .9);
      final answer = answeredBoard('track:$guitar', chains.asked);
      final answered = known.withChanged('track:$guitar', chains, answer);
      expect(answered.boardOf(withPedals(chains)), answer);

      // The next change shows with the words of this one.
      final next = answered.boardOf(withPedals(chains.turned(chorus, 0, .1)))!;
      final KnobsInfo(:pedals) = next.knobs;
      expect(pedals[chorus]!.values[2], const KnobValue(.9, '90%'));
      expect(pedals[chorus]!.values[0], const KnobValue(.1, '45%'));
    });

    test('isOnAt follows the foot', () {
      final board = drawnBoards['track:$guitar']!;
      expect(board.isOnAt(3 * round - 1, delay), isFalse);
      expect(board.isOnAt(3 * round, delay), isTrue);
      expect(board.isOnAt(0, chorus), isTrue);
    });
  });
}
