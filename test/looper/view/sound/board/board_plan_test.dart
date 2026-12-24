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

/// The part of its picture a pedal fills.
Rect _body(BoardPlace place) {
  final rect = _rect(place);
  final inset = rect.width * boardBodyInset(place.kind);
  return Rect.fromLTRB(
    rect.left + inset,
    rect.top,
    rect.right - inset,
    rect.bottom,
  );
}

void main() {
  test('one input is a line, in rows on a deck past five pedals', () {
    expect(BoardPlan([_run('a', 5)]).deck, isNull);
    final many = BoardPlan([_run('a', 9)]);
    expect(many.shape, BoardShape.line);
    expect(many.sections.single.rows, hasLength(2));
  });

  test('two inputs with a few pedals stand one above the other', () {
    BoardShape shape(int a, int b, int shared, {BoardShape? keep}) => BoardPlan(
      [_run('a', a), _run('b', b), _run('s', shared)],
      keep: keep,
    ).shape;
    expect(shape(3, 1, 1), BoardShape.pair);
    expect(shape(2, 2, 2), BoardShape.pair);
    expect(shape(4, 1, 1), BoardShape.rows);
    expect(shape(3, 1, 2), BoardShape.rows);
    expect(shape(1, 1, 3), BoardShape.rows);
    expect(shape(9, 1, 1), BoardShape.box);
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
    final plan = BoardPlan([_run('a', 9), _run('b', 1), []]);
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
              for (final place in section.places)
                (section.rows.isEmpty ? _rect : _body)(place).deflate(0.01),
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

  /// Everything on [plan]'s deck stays on it and touches nothing else there.
  void expectClear(BoardPlan plan, String reason) {
    final deck = plan.deck!.rect;
    final things = [
      for (final section in plan.sections)
        if (section.fold == null) ...[
          for (final place in section.places) _body(place).deflate(0.01),
          Rect.fromLTWH(
            section.addX,
            section.addY - section.addSize / 2,
            section.addSize,
            section.addSize,
          ).deflate(0.01),
        ],
    ];
    for (final (i, one) in things.indexed) {
      expect(deck.expandToInclude(one), deck, reason: '$reason $one');
      for (final other in things.skip(i + 1)) {
        expect(one.overlaps(other), isFalse, reason: reason);
      }
    }
  }

  test('one input shows two full chains on a deck, and none touches '
      'another', () {
    for (final kind in FxStompFaceKind.values) {
      for (var count = 6; count <= 2 * kTrackEffectMax; count++) {
        final plan = BoardPlan([_run('a', count, kind)]);
        expect(plan.deck, BoardDeck.whole);
        expect(plan.sections.single.places, hasLength(count));
        expectClear(plan, '$kind $count');
      }
    }
  });

  test('pedals of every face mixed fit too, and read like a page', () {
    for (var count = 6; count <= 2 * kTrackEffectMax; count++) {
      const kinds = FxStompFaceKind.values;
      final plan = BoardPlan([
        [
          for (var i = 0; i < count; i++)
            (id: 'a$i', kind: kinds[i * 7 % 5 == 3 ? 0 : i % kinds.length]),
        ],
      ]);
      expectClear(plan, '$count');
      final places = plan.sections.single.places;
      for (var i = 1; i < count; i++) {
        final (one, two) = (places[i - 1], places[i]);
        expect(two.row, anyOf(one.row, one.row + 1));
        expect(two.row > one.row || two.x > one.x, isTrue);
      }
    }
  });

  test('the sockets of a row are on one line', () {
    final plan = BoardPlan([
      [
        for (var i = 0; i < 12; i++)
          (id: 'a$i', kind: FxStompFaceKind.values[i % 5]),
      ],
    ]);
    final section = plan.sections.single;
    for (final place in section.places) {
      expect(
        place.y + boardJackY(place.kind) * place.scale,
        moreOrLessEquals(section.rows[place.row].jack),
      );
    }
  });

  test('a cable goes down at the end of a row and up at the next', () {
    final plan = BoardPlan([_run('a', 20)]);
    final last = plan.rows.length - 1;
    for (var row = 0; row <= last; row++) {
      expect(plan.holes(row), (up: row > 0, down: row < last));
    }
  });

  test('two inputs with more pedals have a row each, all of one size', () {
    final plan = BoardPlan([_run('a', 5), _run('b', 3), _run('s', 2)]);
    expect(plan.shape, BoardShape.rows);
    expect(plan.rows, hasLength(3));
    expect({for (final each in plan.sections) each.scale}, hasLength(1));
    expect(plan.holes(0), (up: false, down: true));
    expect(plan.holes(1), (up: false, down: true));
    expect(plan.holes(2), (up: true, down: false));
    expectClear(plan, 'rows');
    // Even while one is carried over from a chain that then is too long.
    final kept = BoardPlan([
      _run('a', 12),
      _run('b', 0),
      _run('s', 0),
    ], keep: BoardShape.rows);
    expect(kept.shape, BoardShape.rows);
    expectClear(kept, 'kept');
  });

  test('an input with a long chain has a deck, and a short one has none', () {
    List<List<BoardPedalSize>> runs() => [
      _run('a', 14),
      _run('b', 3),
      _run('s', 9),
    ];
    expect(BoardPlan(runs()).deck, BoardDeck.own);
    expect(BoardPlan(runs(), open: 1).deck, isNull);
    expect(BoardPlan(runs(), sharedOpen: true).deck, BoardDeck.shared);
  });

  test('a pedal let go in any of many rows finds its place', () {
    final section = BoardPlan([_run('a', 100)]).sections.single;
    for (final (i, place) in section.places.indexed) {
      final at = _rect(place).center;
      expect(section.indexAt(at.dx + 1, at.dy, lifted: place.id), i);
    }
  });

  test('a pedal let go in a third row, or in a case, finds its place', () {
    final plan = BoardPlan([_run('a', 12), _run('b', 1), _run('s', 3)]);
    final [own, shared] = plan.sections;
    expect(own.rows, hasLength(greaterThan(1)));
    for (final (i, place) in own.places.indexed) {
      final at = _rect(place).center;
      expect(own.indexAt(at.dx + 1, at.dy, lifted: place.id), i);
    }
    expect(shared.indexAt(1455, 475, lifted: 'a0'), 3);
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
