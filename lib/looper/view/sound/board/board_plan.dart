import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/sound/board/board_cables.dart';
import 'package:segno/looper/view/sound/board/board_layout.dart';
import 'package:segno/looper/view/sound/board/board_motion.dart';

/// How a board stands.
enum BoardShape {
  /// One line of pedals.
  line,

  /// Two inputs with a few pedals each, one above the other, into the pedals
  /// they share.
  pair,

  /// Two inputs with a row of a deck each, and one for the pedals they share.
  rows,

  /// A box of inputs down the left, the pedals of the open one, and the
  /// pedals they all share.
  box,
}

/// How the pedals of a board stand: its shape and its sections.
class BoardPlan {
  /// Lays out [runs]: one, or one for each input and then the shared one.
  /// [open] is the input whose pedals show in a [BoardShape.box], and
  /// [sharedOpen] whether they are folded there and the shared ones stand.
  /// With no runs the cable goes straight through. [keep] is the shape the
  /// board already has while a pedal is carried over it.
  factory(
    List<List<BoardPedalSize>> runs, {
    int open = 0,
    bool sharedOpen = false,
    BoardShape? keep,
  }) {
    if (runs.isEmpty) {
      return const BoardPlan._(BoardShape.line, [], [], 0);
    }
    if (runs.length < 2) {
      final (section, deck) = _stand(
        runs.first,
        deck: BoardDeck.whole,
        left: 310,
        right: 1540,
        largest: 0.68,
        gap: 84,
      );
      return BoardPlan._(BoardShape.line, [section], const [0], 0, deck: deck);
    }
    final own = runs.sublist(0, runs.length - 1);
    final shared = runs.last;
    final most = own.map((run) => run.length).reduce(math.max);
    final fits = shared.length < 2
        ? most <= 3
        : shared.length == 2 && most <= 2;
    if (own.length == 2 && (keep == null ? fits : keep == BoardShape.pair)) {
      // Two shared pedals need more of the board than one.
      final crowded = shared.length > 1;
      final junction = crowded ? 864.0 : 1010.0;
      final gap = crowded ? 64.0 : 84.0;
      double height(List<BoardPedalSize> run) => run.fold(
        0,
        (tallest, pedal) => math.max(
          tallest,
          pedal.kind.size.height * boardFaceScale(pedal.kind),
        ),
      );
      // The two rows stand clear of each other and of the top of the page.
      final (upper, lower) = (height(own.first), height(own.last));
      final largest = [
        0.5,
        if (upper + lower > 0) 2 * (_rowsApart - 26) / (upper + lower),
        if (upper > 0) 2 * (_upperRow - 116) / upper,
      ].reduce(math.min);
      return BoardPlan._(
        BoardShape.pair,
        [
          for (final (i, run) in own.indexed)
            BoardSection.lay(
              run,
              left: 300,
              right: junction - 50,
              centre: _upperRow + i * _rowsApart,
              largest: largest,
              gap: gap,
            ),
          BoardSection.lay(
            shared,
            left: junction + 40,
            right: 1530,
            centre: middle,
            largest: 0.6,
            gap: gap,
          ),
        ],
        const [0, 1, 2],
        junction,
      );
    }
    if (own.length == 2 && (keep == null || keep == BoardShape.rows)) {
      // A row for each input, and one for what they share.
      final rows = BoardSection.packedRows(runs, deck: BoardDeck.whole);
      if (keep != null || rows.first.scale >= _leastOfRows) {
        return BoardPlan._(
          BoardShape.rows,
          rows,
          const [0, 1, 2],
          0,
          deck: BoardDeck.whole,
        );
      }
    }
    final at = open.clamp(0, own.length - 1);
    // One group stands on the board and the other waits in a case on the
    // cable, so an input's pedals have most of the board however many the
    // inputs share. A group with none has nothing to fold.
    final junction = sharedOpen ? 470.0 : 1340.0;
    final (mine, theirs) = (own[at], shared);
    final standing = sharedOpen ? theirs : mine;
    final (stood, deck) = _stand(
      standing,
      deck: sharedOpen ? BoardDeck.shared : BoardDeck.own,
      left: sharedOpen ? junction + 78 : 340,
      right: sharedOpen ? 1530 : junction - 67,
      largest: 0.6,
      gap: standing.length > 3 ? 54 : 64,
    );
    BoardSection put(List<BoardPedalSize> run, Rect fold) => run.isEmpty
        ? BoardSection.lay(
            run,
            left: fold.left,
            right: fold.right,
            centre: middle,
            largest: 0.6,
          )
        : BoardSection.folded(run, fold: fold);
    return BoardPlan._(
      BoardShape.box,
      sharedOpen
          ? [put(mine, ownCase), stood]
          : [stood, put(theirs, sharedCase)],
      [at, own.length],
      junction,
      sharedOpen: sharedOpen,
      deck: deck,
    );
  }

  const new _(
    this.shape,
    this.sections,
    this.runs,
    this.junction, {
    this.sharedOpen = false,
    this.deck,
  });

  /// Stands [run] in one line on the floor while it is short, and in rows on
  /// [deck] once it is not.
  static (BoardSection, BoardDeck?) _stand(
    List<BoardPedalSize> run, {
    required BoardDeck deck,
    required double left,
    required double right,
    required double largest,
    required double gap,
  }) {
    if (run.length <= 5) {
      final line = BoardSection.lay(
        run,
        left: left,
        right: right,
        centre: middle,
        largest: largest,
        gap: gap,
      );
      if (line.scale >= _leastOfLine) return (line, null);
    }
    return (BoardSection.packed(run, deck: deck), deck);
  }

  /// The smallest pedals one line on the floor is good for.
  static const double _leastOfLine = 0.28;

  /// The smallest pedals two inputs share a deck with.
  static const double _leastOfRows = 0.28;

  /// The case an open input's pedals fold into.
  static final Rect ownCase = Rect.fromCenter(
    center: const Offset(340, middle),
    width: 150,
    height: 218,
  );

  /// The case the pedals every input shares fold into.
  static final Rect sharedCase = Rect.fromCenter(
    center: const Offset(1455, middle),
    width: 150,
    height: 218,
  );

  /// The line every single row stands on.
  static const double middle = 475;

  /// The line the first of two inputs' pedals stand on, and how far below it
  /// the second's is.
  static const double _upperRow = 300;
  static const double _rowsApart = 350;

  /// How it stands.
  final BoardShape shape;

  /// The sections on show.
  final List<BoardSection> sections;

  /// Which run each section is.
  final List<int> runs;

  /// Whether the pedals every input shares are the ones that stand in a
  /// [BoardShape.box].
  final bool sharedOpen;

  /// Where the inputs meet in a [BoardShape.pair] or a [BoardShape.box].
  final double junction;

  /// The deck under the pedals, or null while they stand on the floor.
  final BoardDeck? deck;

  /// The rows of that deck.
  List<BoardRow> get rows => [for (final section in sections) ...section.rows];

  /// Whether a cable comes up through the hole at the left of [row], and
  /// whether one goes down through the hole at its right.
  ({bool up, bool down}) holes(int row) => shape == BoardShape.rows
      ? (up: row == 2, down: row < 2)
      : (up: row > 0, down: row < rows.length - 1);

  /// How thick the cables are, where 1 is their own size.
  double get weight => switch (deck) {
    null => 1,
    _ => (rows.first.drop / 52 * 0.6).clamp(0.38, 0.6),
  };

  /// The line input [index] of two comes in on.
  double sourceAt(int index) => shape == BoardShape.rows
      ? rows[index].band.center.dy - 12
      : 286.0 + index * 350;
}

/// What stands at the two ends of a board.
typedef BoardEnds = ({
  /// Whether a pad of tracks is under the speaker.
  bool pad,

  /// Whether any track on it is on.
  bool recording,
});

/// Sends the deck, the junction and all that goes with them to where [plan]
/// has them. What is [fresh] does not come from another board's place.
void sendBoard(BoardMotion motion, BoardPlan plan, {required bool fresh}) {
  final deck = plan.deck;
  motion
    ..send('thin', deck == null ? 0 : 100, jump: fresh)
    ..send('weight', plan.weight * 100, jump: fresh);
  for (final each in BoardDeck.values) {
    motion.send('$each', each == deck ? 100 : 0, from: 0);
    // One that leaves keeps its rails on the way.
    if (each != deck) continue;
    final rows = plan.rows;
    final arrives = motion.value('$each') < 1;
    for (var row = 0; row < rows.length || motion.has('$each on$row'); row++) {
      final on = row < rows.length;
      motion.send('$each on$row', on ? 100 : 0, from: 0, jump: arrives);
      final (:up, :down) = plan.holes(row);
      motion
        ..send('$each up$row', on && up ? 100 : 0, from: 0, jump: arrives)
        ..send('$each down$row', on && down ? 100 : 0, from: 0, jump: arrives);
      if (!on) continue;
      final BoardRow(:band, :hole) = rows[row];
      motion
        ..send('$each top$row', band.top, jump: arrives)
        ..send('$each high$row', band.height, jump: arrives)
        ..send('$each hole$row', hole, jump: arrives);
    }
  }
  switch (plan.shape) {
    case BoardShape.line || BoardShape.rows:
      motion.drop('junction');
    case BoardShape.pair || BoardShape.box:
      motion.send('junction', plan.junction, jump: fresh);
  }
  if (plan.shape case BoardShape.pair || BoardShape.rows) {
    for (final i in [0, 1]) {
      motion.send('source$i', plan.sourceAt(i), jump: fresh);
    }
  }
}

/// Lays every cable of [plan] for this frame. [key] names the board, so each
/// keeps its own swing.
void layBoard(
  BoardCables cables,
  BoardMotion motion,
  BoardPlan plan, {
  required String key,
  required BoardEnds ends,
  required String? lifted,
  required List<double> inputs,
  required double others,
  required int open,
}) {
  cables.clear();
  const middle = BoardPlan.middle;
  final thin = motion.value('thin') / 100;
  final weight = motion.value('weight', or: 100) / 100;
  void swung(String name, CableEnd a, CableEnd b) =>
      cables.run(a, b, motion.swing('$key$name', a.at, b.at), weight: weight);
  Offset through(int index, Offset source, {bool up = false}) => laySection(
    cables,
    motion,
    key: key,
    index: index,
    section: plan.sections[index],
    source: source,
    fromHole: up,
    lifted: lifted,
    firstAlone:
        plan.shape == BoardShape.line && plan.sections[index].places.isEmpty,
    thin: thin,
    weight: weight,
  );
  void level(String name, Offset from, Offset to) {
    final reach = ((to.dx - from.dx) * 0.5).clamp(14.0, 150.0);
    final sag = math.min(30, reach * 0.25).toDouble();
    swung(
      name,
      (at: from, toward: from.translate(reach, sag)),
      (at: to, toward: to.translate(-reach, sag)),
    );
  }

  Offset past(int index, Offset source) {
    final fold = plan.sections[index].fold;
    if (fold == null) return through(index, source);
    // Under the case at both ends.
    final into = Offset(fold.left + 8, middle);
    if ((source.dy - middle).abs() < 40) {
      level('c$index', source, into);
    } else {
      // Down between the box of inputs and the case.
      swung(
        'c$index',
        (at: source, toward: source.translate(74, 0)),
        (at: into, toward: into.translate(-46, 0)),
      );
    }
    return Offset(fold.right - 8, middle);
  }

  Offset out;
  switch (plan.shape) {
    case BoardShape.line:
      cables.collar(225, middle);
      const from = Offset(243, middle);
      out = plan.sections.isEmpty ? from : through(0, from);
    case BoardShape.pair:
      final x = motion.value('junction', or: plan.junction);
      for (var i = 0; i < 2; i++) {
        final y = motion.value('source$i', or: plan.sourceAt(i));
        cables.collar(206, y);
        final from = through(i, Offset(224, y));
        final to = Offset(x, i == 0 ? 447 : 503);
        swung(
          'j$i',
          (
            at: from,
            toward: from.translate(math.min(90, (x - from.dx) * 0.6), 0),
          ),
          (at: to, toward: to.translate(0, i == 0 ? -90 : 90)),
        );
      }
      cables.junction(Offset(x, middle), const Size(46, 56));
      out = through(2, Offset(x + 23, middle));
    case BoardShape.rows:
      for (var i = 0; i < 2; i++) {
        final y = motion.value('source$i', or: plan.sourceAt(i));
        cables.collar(206, y);
        final from = through(i, Offset(224, y));
        final hole = motion.holeAt(plan.rows[i], down: true);
        swung(
          'j$i',
          (
            at: from,
            toward: from.translate(math.min(200, (hole.dx - from.dx) * 0.4), 6),
          ),
          (at: hole, toward: hole.translate(-6, 60)),
        );
      }
      out = through(2, motion.holeAt(plan.rows.last, down: false), up: true);
    case BoardShape.box:
      final x = motion.value('junction', or: plan.junction);
      final y = inputs[open.clamp(0, inputs.length - 1)];
      final from = Offset(206, others);
      // Under the pedals of the open input on the floor, and under their deck
      // once they have one: then it comes to the junction from above.
      final under = motion.deckShown(BoardDeck.own);
      final to = Offset(x, 516 + (447 - 516) * under);
      final hang = motion.swing('${key}loom', from, to);
      final shared = ((1340 - x) / 870).clamp(0.0, 1.0);
      double on(double floor, double deck) => floor + (deck - floor) * under;
      // From a box of few inputs it drops first, clear of the pedals or the
      // case.
      final short = ((790 - others) / 424).clamp(0.0, 1.0);
      final a = Offset(
        from.dx +
            (x - from.dx) *
                on(0.04 + (0.32 + 0.1 * shared) * (1 - short), 0.36) +
            hang.dx,
        on(
              math.max(850 - 60 * shared + 150 * short * (1 - shared), others),
              others + 20,
            ) +
            hang.dy * 0.3,
      );
      final b = Offset(
        x,
        on(890 - (150 - 60 * short) * shared, 300) + hang.dy * 0.3,
      );
      cables
        ..loomIsCable = inputs.length == 2
        ..loom.moveTo(from.dx, from.dy)
        ..loom.cubicTo(a.dx, a.dy, b.dx, b.dy, to.dx, to.dy)
        ..loomLabel = _along(
          from,
          a,
          b,
          to,
          0.6 + 0.27 * (1 - shared),
        ).translate(110 * (1 - shared) - 40 * shared, 0)
        ..collar(203, y);
      if (inputs.length == 2) {
        cables.collar(203, others);
      } else {
        cables.loomEnds(from, to, up: under < 0.5);
      }
      if (under > 0) cables.over = motion.deckAt(BoardDeck.own);
      final own = past(0, Offset(221, y));
      final reach = ((x - 22 - own.dx) * 0.5).clamp(14.0, 150.0);
      final sag = math.min(30, reach * 0.25).toDouble();
      // From the side, or from below when it comes out of a deck's last row.
      final into = Offset.lerp(
        Offset(x - 22, middle),
        Offset(x, middle + 26),
        under,
      )!;
      swung(
        'j',
        (at: own, toward: own.translate(reach, sag * (1 - under))),
        (
          at: into,
          toward: Offset.lerp(
            into.translate(-reach, sag),
            into.translate(0, math.max(60, (own.dy - into.dy) * 0.9)),
            under,
          )!,
        ),
      );
      cables.junction(Offset(x, middle), const Size(52, 56));
      out = past(1, Offset(x + 26, middle));
  }
  if (!ends.pad) {
    final at = cables.plug(const Offset(1591, 404), right: false, socket: true);
    swung(
      'x',
      (
        at: out,
        toward: out.translate(((at.dx - out.dx) * 0.8).clamp(10.0, 130.0), 16),
      ),
      (
        at: at,
        toward: at.translate(0, 50 + math.max(0, out.dy - at.dy - 60) * 0.75),
      ),
    );
    return;
  }
  final at = cables.plug(const Offset(1591, 292), right: false, socket: true);
  level('x', out, const Offset(1555, middle));
  swung(
    'u',
    (at: const Offset(1577, 449), toward: const Offset(1577, 410)),
    (at: at, toward: at.translate(0, 40)),
  );
  cables.junction(const Offset(1577, middle), const Size(46, 56));
  if (!ends.recording) return;
  swung(
    'v',
    (at: const Offset(1577, 501), toward: const Offset(1577, 520)),
    (at: const Offset(1577, 532), toward: const Offset(1577, 512)),
  );
  cables.padPlug(const Offset(1577, 532));
}

/// The place [t] of the way along a curve.
Offset _along(Offset from, Offset a, Offset b, Offset to, double t) {
  final m = 1 - t;
  return from * (m * m * m) +
      a * (3 * m * m * t) +
      b * (3 * m * t * t) +
      to * (t * t * t);
}
