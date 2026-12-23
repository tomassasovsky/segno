import 'dart:math' as math;
import 'dart:ui';

import 'package:segno/looper/view/fx/stomp/fx_stomp_spec.dart';

/// One pedal to place: its identity on the board and the face it has.
typedef BoardPedalSize = ({String id, FxStompFaceKind kind});

/// The share of a face's width left of its body, where its socket stands out.
double boardBodyInset(FxStompFaceKind kind) => switch (kind) {
  FxStompFaceKind.treadle || FxStompFaceKind.rocker => 0.053,
  FxStompFaceKind.module => 0.089,
  FxStompFaceKind.box || FxStompFaceKind.window => 0.067,
};

/// The share of a face's width outside its sockets. Below zero where they
/// reach past the picture.
double boardEdge(FxStompFaceKind kind) => boardBodyInset(kind) - 0.058;

/// A tall face is drawn smaller, so a row of pedals looks even.
double boardFaceScale(FxStompFaceKind kind) => switch (kind) {
  FxStompFaceKind.module => 0.82,
  FxStompFaceKind.rocker => 0.92,
  FxStompFaceKind.window => 0.94,
  FxStompFaceKind.treadle || FxStompFaceKind.box => 1,
};

/// Where the sockets are, down from the top of the face: on one line for
/// every pedal of a row, whatever its face.
double boardJackY(FxStompFaceKind kind) =>
    kind.size.height / 2 - 213 / boardFaceScale(kind);

/// How far down a face its footswitch starts, as a share of its height.
double boardSwitchTop(FxStompFaceKind kind) => switch (kind) {
  FxStompFaceKind.module => 0.78,
  FxStompFaceKind.rocker => 0.80,
  FxStompFaceKind.window => 0.70,
  FxStompFaceKind.box => 0.72,
  FxStompFaceKind.treadle => 0.60,
};

/// Where one pedal stands: its top left corner, its scale and its row.
class BoardPlace {
  /// Creates a [BoardPlace].
  const new({
    required this.id,
    required this.kind,
    required this.x,
    required this.y,
    required this.scale,
    required this.row,
  });

  /// The pedal.
  final String id;

  /// Its face.
  final FxStompFaceKind kind;

  /// The left of its picture, before the board is slid.
  final double x;

  /// The top of its picture.
  final double y;

  /// The size of the picture against its own.
  final double scale;

  /// The row it is in, from 0.
  final int row;

  /// The width it takes.
  double get width => kind.size.width * scale;
}

/// A run of pedals on one cable, laid out between two edges.
class BoardSection {
  const new _({
    required this.left,
    required this.right,
    required this.centre,
    required this.places,
    required this.addX,
    required this.addY,
    required this.addSize,
    required this.turns,
    this.open,
    this.fold,
  });

  /// Lays [pedals] out from [left] to [right] round the line [centre], as
  /// large as fits up to [largest]. However many there are, all are on show.
  ///
  /// More than [wrapAfter] of them stand in rows of about that many, up to
  /// [mostRows], and in more rows when that makes them larger. [gap] is the
  /// most cable there is between two pedals. In three rows it is shorter when
  /// they would be smaller with it. Of more than three rows can show well, only
  /// the few with the pedal [near] are large, and none is under [floor].
  factory lay(
    List<BoardPedalSize> pedals, {
    required double left,
    required double right,
    required double centre,
    required double largest,
    int? wrapAfter,
    int mostRows = 2,
    double gap = 84,
    double floor = 824,
    String? near,
  }) {
    final wraps = wrapAfter != null && pedals.length > wrapAfter;
    final few = wraps
        ? math.min(mostRows, (pedals.length / wrapAfter).ceil())
        : 1;
    double body(BoardPedalSize pedal) => 1 - 2 * boardEdge(pedal.kind);
    double unit(List<BoardPedalSize> line) => line.fold(
      0,
      (sum, pedal) => sum + 450 * boardFaceScale(pedal.kind) * body(pedal),
    );
    ({List<List<BoardPedalSize>> lines, double scale, double gap}) fit(
      int count,
    ) {
      final cut = (pedals.length / count).ceil();
      final lines = [
        for (var i = 0; i < count; i++)
          pedals.sublist(
            math.min(i * cut, pedals.length),
            math.min((i + 1) * cut, pedals.length),
          ),
      ];
      double room(int row) => right - left - (row == count - 1 ? addMost : 0);
      var scale = wraps ? math.min(largest, _rowsOf(count).$1) : largest;
      for (final (i, line) in lines.indexed) {
        if (line.isEmpty) continue;
        scale = math.min(
          scale,
          count > 2
              ? room(i) / (unit(line) + _leastGap * line.length)
              : (room(i) - gap * line.length) / unit(line),
        );
      }
      var between = gap;
      for (final (i, line) in lines.indexed) {
        if (line.isEmpty) continue;
        between = math.min(
          between,
          (room(i) - unit(line) * scale) / line.length,
        );
      }
      return (lines: lines, scale: scale, gap: between);
    }

    var best = fit(few);
    if (wraps && few < 3) {
      final more = fit(3);
      // Another row has to be worth it.
      if (more.scale > best.scale * 1.1) best = more;
    }
    if (wraps && best.scale < _leastScale) {
      return BoardSection._zoomed(
        pedals,
        left: left,
        right: right,
        centre: centre,
        floor: floor,
        near: near,
      );
    }
    final (:lines, :scale, gap: between) = best;
    final (_, stands) = _rowsOf(lines.length);
    final places = <BoardPlace>[];
    var addX = 0.0;
    var addY = centre;
    for (final (row, line) in lines.indexed) {
      final last = row == lines.length - 1;
      final wide =
          unit(line) * scale +
          between * (line.length - (last ? 0 : 1)) +
          (last && pedals.isNotEmpty ? addMost : 0);
      final y = wraps ? stands[row] : centre;
      var x = wraps ? left : left + (right - left - wide) / 2;
      for (final pedal in line) {
        final own = scale * boardFaceScale(pedal.kind);
        final width = pedal.kind.size.width * own;
        places.add(
          BoardPlace(
            id: pedal.id,
            kind: pedal.kind,
            x: x - width * boardEdge(pedal.kind),
            y: y - pedal.kind.size.height * own / 2,
            scale: own,
            row: row,
          ),
        );
        x += width * body(pedal) + between;
      }
      addX = x;
      addY = y;
    }
    return BoardSection._(
      left: left,
      right: right,
      centre: centre,
      places: places,
      addX: pedals.isEmpty ? left + (right - left) / 2 - addMost / 2 : addX,
      addY: addY,
      addSize: addMost,
      turns: [
        for (var i = 1; i < lines.length; i++) (stands[i - 1] + stands[i]) / 2,
      ],
    );
  }

  /// Lays [pedals] out with one row of a few large, the few with [near] or
  /// the first, and the others in small rows over and under it.
  factory _zoomed(
    List<BoardPedalSize> pedals, {
    required double left,
    required double right,
    required double centre,
    required double floor,
    required String? near,
  }) {
    const top = 150.0;
    final high = floor - top;
    final room = right - left - addMost;
    final few = room ~/ 185;
    final at = math.max(0, pedals.indexWhere((each) => each.id == near));
    // The last of them are as many as the others.
    final from = math.min(at ~/ few * few, pedals.length - few);
    final to = from + few;
    var widest = 0.0;
    var tallest = 0.0;
    for (final (id: _, :kind) in pedals) {
      widest = math.max(widest, kind.size.width * boardFaceScale(kind));
      tallest = math.max(tallest, kind.size.height * boardFaceScale(kind));
    }
    final large = math.min(_twoRows.$1, room / few / (widest + _leastGap));
    final tall = tallest * large + 26;
    // As many in a small row as shows them largest, wherever the open one is:
    // it can split one of them in two.
    var many = few;
    var low = 0.0;
    var small = 0.0;
    for (var each = few; each < pedals.length + few; each += few) {
      final rows = (pedals.length / each).ceil() + (each > few ? 1 : 0);
      final height = math.min(_highestSmall, (high - tall) / rows);
      final scale = math.min(
        (height - 10) / tallest,
        room / each / (widest + _smallGap),
      );
      if (scale > small) (many, low, small) = (each, height, scale);
    }
    // A small pedal keeps its column whichever row is open: those of the open
    // one leave a place empty, and what is after them goes under it.
    final rows = [
      for (var i = 0; i < from; i += many) (i, math.min(i + many, from)),
      (from, to),
      for (var i = to; i < pedals.length; i += many - i % many)
        (i, math.min(i + many - i % many, pedals.length)),
    ];
    final open = (from / many).ceil();
    final places = <BoardPlace>[];
    final turns = <double>[];
    var y = top + (high - tall - low * (rows.length - 1)) / 2;
    for (final (row, (start, end)) in rows.indexed) {
      if (row > 0) turns.add(y);
      final column = room / (row == open ? few : many);
      final height = row == open ? tall : low;
      for (var i = start; i < end; i++) {
        final (:id, :kind) = pedals[i];
        final own = (row == open ? large : small) * boardFaceScale(kind);
        places.add(
          BoardPlace(
            id: id,
            kind: kind,
            x:
                left +
                column * ((row == open ? i - start : i % many) + 0.5) -
                kind.size.width * own / 2,
            y: y + (height - kind.size.height * own) / 2,
            scale: own,
            row: row,
          ),
        );
      }
      y += height;
    }
    final last = rows.length - 1;
    return BoardSection._(
      left: left,
      right: right,
      centre: centre,
      places: places,
      // In the same place whichever row is open.
      addX: left + room + 8,
      addY: y - (last == open ? tall : low) / 2,
      addSize: last == open ? addMost : low.clamp(44, 64),
      turns: turns,
      open: open,
    );
  }

  /// Folds [pedals] into a case that fills [fold]: small pictures of all of
  /// them, as large as fit over the words at its foot.
  factory folded(List<BoardPedalSize> pedals, {required Rect fold}) {
    const across = 6.0;
    const down = 9.0;
    final room = Rect.fromLTRB(
      fold.left + 12,
      fold.top + 20,
      fold.right - 12,
      fold.bottom - 58,
    );
    var columns = 1;
    var high = 0.0;
    for (var tried = 1; tried <= pedals.length; tried++) {
      final rows = (pedals.length / tried).ceil();
      final width = (room.width - across * (tried - 1)) / tried;
      final fits = [
        (room.height - down * (rows - 1)) / rows,
        // The widest face against its height.
        width / FxStompFaceKind.treadle.size.aspectRatio,
        _largestSmall,
      ].reduce(math.min);
      // As wide as they can stand without being smaller.
      if (fits >= high) (columns, high) = (tried, fits);
    }
    final rows = (pedals.length / columns).ceil();
    final places = <BoardPlace>[];
    var y = room.center.dy - (rows * high + (rows - 1) * down) / 2;
    for (var row = 0; row < rows; row++) {
      final line = pedals.skip(row * columns).take(columns).toList();
      double width(BoardPedalSize pedal) => high * pedal.kind.size.aspectRatio;
      var x =
          room.center.dx -
          (line.fold<double>(0, (sum, each) => sum + width(each)) +
                  across * (line.length - 1)) /
              2;
      for (final pedal in line) {
        places.add(
          BoardPlace(
            id: pedal.id,
            kind: pedal.kind,
            x: x,
            y: y,
            scale: high / pedal.kind.size.height,
            row: row,
          ),
        );
        x += width(pedal) + across;
      }
      y += high + down;
    }
    return BoardSection._(
      left: fold.left,
      right: fold.right,
      centre: fold.center.dy,
      places: places,
      addX: fold.center.dx - addMost / 2,
      addY: fold.center.dy,
      addSize: addMost,
      turns: const [],
      fold: fold,
    );
  }

  /// The side of the button that adds a pedal, where there is room for it.
  static const double addMost = 104;

  /// The largest scale of a pedal in two rows, and the line each stands on.
  static const _twoRows = (0.42, [296.0, 668.0]);

  /// The same for three rows.
  static const _threeRows = (0.26, [262.0, 487.0, 712.0]);

  /// The smallest a pedal is while every row is as large as the others.
  static const double _leastScale = 0.25;

  /// The least cable between two pedals of three rows, against their size.
  static const double _leastGap = 150;

  /// The highest a small row is beside the open one.
  static const double _highestSmall = 120;

  /// The least cable between two pedals of a small row, against their size.
  static const double _smallGap = 50;

  static (double, List<double>) _rowsOf(int count) =>
      count == 3 ? _threeRows : _twoRows;

  /// The line a cable crosses on to reach [row] from the one above.
  double crossing(int row) => turns[row - 1] + (open == null ? 5 : 0);

  /// The row at the height [y].
  int rowAt(double y) => turns.where((turn) => y > turn).length;

  /// The pedal of a small row nearest to [x], [y], or null off those rows.
  BoardPlace? smallAt(double x, double y) {
    if (open == null || x < left - 20 || x > right) return null;
    final row = rowAt(y);
    if (row == open || y < 150 || y > 824) return null;
    double away(BoardPlace place) => (place.x + place.width / 2 - x).abs();
    return places
        .where((place) => place.row == row)
        .reduce((a, b) => away(b) < away(a) ? b : a);
  }

  /// How far a pedal at [scale] is from the size of the small rows, at 0, to
  /// that of the large one, at 1.
  double grown(double scale) {
    if (open == null) return 1;
    double size(BoardPlace place) => place.scale / boardFaceScale(place.kind);
    final small = size(places.firstWhere(isSmall));
    final large = size(places.firstWhere((place) => !isSmall(place)));
    return ((scale - small) / (large - small)).clamp(0, 1);
  }

  /// Whether [place] is in a small row, which opens before its pedals do.
  bool isSmall(BoardPlace place) => open != null && place.row != open;

  /// The highest a small picture in a case is.
  static const double _largestSmall = 80;

  /// The left edge.
  final double left;

  /// The right edge.
  final double right;

  /// The line the pedals stand round.
  final double centre;

  /// The pedals, in order.
  final List<BoardPlace> places;

  /// The left of the button that adds a pedal at the end.
  final double addX;

  /// The middle of that button.
  final double addY;

  /// The side of that button.
  final double addSize;

  /// Where one row ends and the next begins, from the top.
  final List<double> turns;

  /// The row that is large while the others are small, or null when all are
  /// alike.
  final int? open;

  /// How many rows it has.
  int get rows => turns.length + 1;

  /// The case its pedals are folded into, or null while they stand on the
  /// board.
  final Rect? fold;

  /// How far [x], [y] is outside the section.
  double distance(double x, double y) {
    final dx = x < left
        ? left - x
        : x > right
        ? x - right
        : 0.0;
    return math.sqrt(dx * dx + (y - centre) * (y - centre));
  }

  /// Where in the order a pedal let go at [x], [y] would stand, not counting
  /// the pedal [lifted].
  int indexAt(double x, double y, {required String lifted}) {
    // Into a case it goes behind the others.
    if (fold != null) return places.where((each) => each.id != lifted).length;
    final row = rowAt(y);
    return places
        .where((place) => place.id != lifted)
        .where(
          (place) =>
              place.row < row ||
              (place.row == row && place.x + place.width / 2 < x),
        )
        .length;
  }
}
