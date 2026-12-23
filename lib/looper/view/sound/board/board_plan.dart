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
  /// board already has while a pedal is carried over it. [near] is the pedal
  /// whose row is large when there are too many for every row to be.
  factory(
    List<List<BoardPedalSize>> runs, {
    int open = 0,
    bool sharedOpen = false,
    BoardShape? keep,
    String? near,
  }) {
    if (runs.isEmpty) {
      return const BoardPlan._(BoardShape.line, [], [], 0);
    }
    if (runs.length < 2) {
      final line = runs.first;
      return BoardPlan._(
        BoardShape.line,
        [
          BoardSection.lay(
            line,
            left: line.length > 5 ? 325 : 310,
            right: 1540,
            centre: middle,
            largest: 0.68,
            wrapAfter: 5,
            near: near,
          ),
        ],
        const [0],
        0,
      );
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
    final at = open.clamp(0, own.length - 1);
    // One group stands on the board and the other waits in a case on the
    // cable, so an input's pedals have most of the board however many the
    // inputs share. A group with none has nothing to fold.
    final junction = sharedOpen ? 660.0 : 1290.0;
    BoardSection stand(List<BoardPedalSize> run, double a, double b) =>
        BoardSection.lay(
          run,
          left: a,
          right: b,
          centre: middle,
          largest: 0.6,
          wrapAfter: 5,
          near: near,
          // The thick cable passes under an input's own pedals.
          floor: sharedOpen ? 824 : 772,
          mostRows: 3,
          gap: switch (run.length) {
            <= 3 => 64,
            <= 10 => 54,
            _ => 40,
          },
        );
    final (mine, theirs) = (own[at], shared);
    return BoardPlan._(
      BoardShape.box,
      [
        if (sharedOpen && mine.isNotEmpty)
          BoardSection.folded(mine, fold: ownCase)
        else
          stand(mine, 340, junction - 67),
        if (!sharedOpen && theirs.isNotEmpty)
          BoardSection.folded(theirs, fold: sharedCase)
        else
          stand(theirs, junction + 78, 1530),
      ],
      [at, own.length],
      junction,
      sharedOpen: sharedOpen,
    );
  }

  const new _(
    this.shape,
    this.sections,
    this.runs,
    this.junction, {
    this.sharedOpen = false,
  });

  /// The case an open input's pedals fold into.
  static final Rect ownCase = Rect.fromCenter(
    center: const Offset(466, middle),
    width: 200,
    height: 270,
  );

  /// The case the pedals every input shares fold into.
  static final Rect sharedCase = Rect.fromCenter(
    center: const Offset(1449, middle),
    width: 164,
    height: 210,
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

  /// Where the inputs meet, unless the board is one [BoardShape.line].
  final double junction;
}

/// What stands at the two ends of a board.
typedef BoardEnds = ({
  /// Whether a pad of tracks is under the speaker.
  bool pad,

  /// Whether any track on it is on.
  bool recording,
});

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
  required int open,
}) {
  cables.clear();
  const middle = BoardPlan.middle;
  void swung(String name, CableEnd a, CableEnd b) =>
      cables.run(a, b, motion.swing('$key$name', a.at, b.at));
  Offset through(int index, Offset source) => laySection(
    cables,
    motion,
    key: key,
    index: index,
    section: plan.sections[index],
    source: source,
    lifted: lifted,
    firstAlone:
        plan.shape == BoardShape.line && plan.sections[index].places.isEmpty,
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
    level('c$index', source, Offset(fold.left + 8, middle));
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
        final y = 286.0 + i * 350;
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
    case BoardShape.box:
      final x = motion.value('junction', or: plan.junction);
      final y = inputs[open.clamp(0, inputs.length - 1)];
      const from = Offset(206, 790);
      final hang = motion.swing('${key}loom', from, Offset(x, 503));
      cables.loom
        ..moveTo(from.dx, from.dy)
        ..cubicTo(
          from.dx + (x - from.dx) * 0.36 + hang.dx,
          850 + hang.dy * 0.3,
          x,
          890 + hang.dy * 0.3,
          x,
          516,
        );
      cables
        ..loomEnds(from, Offset(x, 516))
        ..collar(203, y);
      final own = past(0, Offset(221, y));
      level('j', own, Offset(x - 22, middle));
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
      (at: at, toward: at.translate(0, 50)),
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

/// Where the middle of the label on the thick cable goes: under the case of
/// the shared pedals while an input's own stand, and in the free corner under
/// that input's case while the shared ones do.
Offset loomLabel(BoardMotion motion, double junction) {
  final own = ((junction - 660) / 630).clamp(0.0, 1.0);
  final t = 0.6 + 0.27 * own;
  final m = 1 - t;
  const from = Offset(206, 790);
  final to = Offset(junction, 516);
  final a = Offset(from.dx + (junction - from.dx) * 0.36, 850);
  final b = Offset(junction, 890);
  return (from * (m * m * m) +
          a * (3 * m * m * t) +
          b * (3 * m * t * t) +
          to * (t * t * t))
      .translate(110 * own, 0);
}
