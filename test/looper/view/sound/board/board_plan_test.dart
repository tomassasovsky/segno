import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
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
              section.addY - BoardSection.addSize / 2,
              BoardSection.addSize,
              BoardSection.addSize,
            ),
          ],
        ];
        for (final (i, one) in things.indexed) {
          expect(one.right, lessThan(1545), reason: reason);
          for (final other in things.skip(i + 1)) {
            expect(one.overlaps(other), isFalse, reason: reason);
          }
        }
        expect(plan.sections.every((s) => s.over == 0), isTrue, reason: reason);
      }
    }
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
