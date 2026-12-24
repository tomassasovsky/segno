import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_spec.dart';
import 'package:segno/looper/view/sound/board/board_layout.dart';
import 'package:segno/looper/view/sound/board/board_plan.dart';

List<BoardPedalSize> _run(
  String name,
  int count, [
  FxStompFaceKind kind = FxStompFaceKind.treadle,
]) => [for (var i = 0; i < count; i++) (id: '$name$i', kind: kind)];

Rect _rect(BoardPlace place) => Rect.fromLTWH(
  place.x,
  place.y,
  place.width,
  place.kind.size.height * place.scale,
);

void main() {
  test('one input is a line, in two rows past five pedals', () {
    expect(BoardPlan([_run('a', 5)]).sections.single.rows, 1);
    final many = BoardPlan([_run('a', 9)]);
    expect(many.shape, BoardShape.line);
    expect(many.sections.single.rows, 2);
  });

  test('two inputs with a few pedals stand one above the other', () {
    BoardShape shape(int a, int b, int shared, {BoardShape? keep}) => BoardPlan(
      [_run('a', a), _run('b', b), _run('s', shared)],
      keep: keep,
    ).shape;
    expect(shape(3, 1, 1), BoardShape.pair);
    expect(shape(2, 2, 2), BoardShape.pair);
    expect(shape(4, 1, 1), BoardShape.box);
    expect(shape(3, 1, 2), BoardShape.box);
    expect(shape(1, 1, 3), BoardShape.box);
    // A pedal carried over the board does not turn it into another.
    expect(shape(4, 1, 1, keep: BoardShape.pair), BoardShape.pair);
  });

  test('more inputs show the pedals of the open one', () {
    final plan = BoardPlan([
      _run('a', 1),
      _run('b', 2),
      _run('c', 0),
      _run('s', 1),
    ], open: 1);
    expect(plan.shape, BoardShape.box);
    expect(plan.runs, [1, 3]);
    expect(plan.sections.first.places.map((p) => p.id), ['b0', 'b1']);
  });

  test('no pedal or button of two inputs touches another', () {
    for (final kind in FxStompFaceKind.values) {
      for (final (a, b, shared) in [
        for (var a = 0; a < 4; a++)
          for (var b = 0; b < 4; b++)
            for (var shared = 0; shared < 3; shared++) (a, b, shared),
      ]) {
        final plan = BoardPlan([
          _run('a', a, kind),
          _run('b', b, kind),
          _run('s', shared, kind),
        ]);
        if (plan.shape != BoardShape.pair) continue;
        final reason = '$kind $a $b $shared';
        final things = [
          for (final section in plan.sections) ...[
            for (final place in section.places) _rect(place),
            Rect.fromLTWH(
              section.addX,
              section.addY - section.addSize / 2,
              section.addSize,
              section.addSize,
            ),
          ],
        ];
        for (final (i, one) in things.indexed) {
          expect(one.right, lessThan(1545), reason: reason);
          for (final other in things.skip(i + 1)) {
            expect(one.overlaps(other), isFalse, reason: reason);
          }
        }
      }
    }
  });

  test('one group of the box stands and the other is in its case', () {
    final runs = [_run('a', 10), _run('b', 2), _run('s', 3)];
    for (final sharedOpen in [false, true]) {
      final plan = BoardPlan(runs, sharedOpen: sharedOpen);
      expect(plan.sharedOpen, sharedOpen);
      final [own, shared] = plan.sections;
      final (open, folded) = sharedOpen ? (shared, own) : (own, shared);
      expect(open.fold, isNull);
      expect(
        folded.fold,
        sharedOpen ? BoardPlan.ownCase : BoardPlan.sharedCase,
      );
      for (final place in folded.places) {
        expect(folded.fold!.contains(_rect(place).topLeft), isTrue);
        expect(folded.fold!.contains(_rect(place).bottomRight), isTrue);
      }
      expect(folded.places, hasLength(sharedOpen ? 10 : 3));
    }
  });

  test('a group with no pedals has no case', () {
    final plan = BoardPlan([_run('a', 6), _run('b', 1), []]);
    expect(plan.shape, BoardShape.box);
    expect(plan.sections.map((section) => section.fold), [null, null]);
  });

  test('however many pedals the box has, all are on the board and none '
      'touches another', () {
    for (final kind in FxStompFaceKind.values) {
      for (final sharedOpen in [false, true]) {
        for (var count = 1; count <= kTrackEffectMax; count++) {
          final plan = BoardPlan([
            _run('a', count, kind),
            _run('b', 4, kind),
            _run('s', count, kind),
          ], sharedOpen: sharedOpen);
          if (plan.shape != BoardShape.box) continue;
          for (final section in plan.sections) {
            final reason = '$kind $count $sharedOpen ${section.fold}';
            expect(section.places, hasLength(count), reason: reason);
            final things = [
              for (final place in section.places) _rect(place).deflate(0.01),
              if (section.fold == null)
                Rect.fromLTWH(
                  section.addX,
                  section.addY - section.addSize / 2,
                  section.addSize,
                  section.addSize,
                ),
            ];
            for (final (i, one) in things.indexed) {
              for (final other in things.skip(i + 1)) {
                expect(one.overlaps(other), isFalse, reason: reason);
              }
            }
          }
        }
      }
    }
  });

  test('one input shows two full chains, and none touches another', () {
    for (final kind in FxStompFaceKind.values) {
      for (var count = 1; count <= 2 * kTrackEffectMax; count++) {
        final section = BoardPlan([
          _run('a', count, kind),
        ], near: 'a${count ~/ 3 * (count % 4)}').sections.single;
        final reason = '$kind $count';
        expect(section.places, hasLength(count), reason: reason);
        final things = [
          for (final place in section.places) _rect(place).deflate(0.01),
          Rect.fromLTWH(
            section.addX,
            section.addY - section.addSize / 2,
            section.addSize,
            section.addSize,
          ),
        ];
        // Clear of the input, the speaker, the page's top and the bottom row.
        const board = Rect.fromLTRB(300, 100, 1560, 880);
        for (final (i, one) in things.indexed) {
          expect(board.expandToInclude(one), board, reason: '$reason $one');
          for (final other in things.skip(i + 1)) {
            expect(one.overlaps(other), isFalse, reason: reason);
          }
        }
      }
    }
  });

  test('more pedals than three rows show well stand in short rows, the one '
      'with the pedal asked for large', () {
    final runs = [_run('a', 60)];
    expect(BoardPlan([_run('a', 16)]).sections.single.open, isNull);
    // Under their own row, whose first places they leave empty.
    expect(BoardPlan(runs).sections.single.open, 1);
    final section = BoardPlan(runs, near: 'a30').sections.single;
    final open = section.places.firstWhere((each) => each.id == 'a30').row;
    expect(section.open, open);
    for (final place in section.places) {
      expect(section.isSmall(place), place.row != open);
      expect(place.scale, place.row == open ? greaterThan(0.3) : lessThan(0.2));
    }
  });

  test('a small pedal keeps its place in its row whichever are large', () {
    for (final count in [17, 40, 61, 128]) {
      final runs = [_run('a', count)];
      final columns = <String, double>{};
      for (var near = 0; near < count; near++) {
        final section = BoardPlan(runs, near: 'a$near').sections.single;
        expect(section.isSmall(section.places[near]), isFalse);
        for (final place in section.places.where(section.isSmall)) {
          final middle = place.x + place.width / 2;
          expect(
            columns.putIfAbsent(place.id, () => middle),
            moreOrLessEquals(middle),
          );
          expect(
            section.empty?.contains(Offset(middle, place.y + 20)) ?? false,
            isFalse,
          );
        }
      }
    }
  });

  test('a pedal let go in any of many rows finds its place', () {
    for (final near in ['a0', 'a50', 'a99']) {
      final section = BoardPlan([_run('a', 100)], near: near).sections.single;
      for (final (i, place) in section.places.indexed) {
        final at = _rect(place).center;
        expect(section.indexAt(at.dx + 1, at.dy, lifted: place.id), i);
        expect(section.rowAt(at.dy), place.row);
        expect(
          section.smallAt(at.dx, at.dy)?.id,
          section.isSmall(place) ? place.id : null,
        );
      }
    }
  });

  test('a pedal let go in a third row, or in a case, finds its place', () {
    final plan = BoardPlan([_run('a', 12), _run('b', 1), _run('s', 3)]);
    final [own, shared] = plan.sections;
    expect(own.rows, 3);
    for (final (i, place) in own.places.indexed) {
      final at = _rect(place).center;
      expect(own.indexAt(at.dx + 1, at.dy, lifted: place.id), i);
    }
    expect(shared.indexAt(1449, 475, lifted: 'a0'), 3);
  });

  test('a pedal let go stands where the finger is', () {
    final section = BoardPlan([_run('a', 3)]).sections.single;
    final [first, second, third] = section.places;
    double middle(BoardPlace place) => place.x + place.width / 2;
    int at(double x) => section.indexAt(x, 475, lifted: 'a0');
    expect(at(middle(first)), 0);
    expect(at(middle(second) + 10), 1);
    expect(at(middle(third) + 10), 2);
  });
}
