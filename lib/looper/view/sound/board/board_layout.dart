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
    required this.over,
    required this.rows,
    this.fold,
  });

  /// Lays [pedals] out from [left] to [right] round the line [centre], as
  /// large as fits up to [largest]. When [smallest] does not fit either, the
  /// row is [over] wide and slides.
  ///
  /// More than [wrapAfter] of them stand in rows of about that many, up to
  /// [mostRows]. [gap] is the cable between two pedals.
  factory lay(
    List<BoardPedalSize> pedals, {
    required double left,
    required double right,
    required double centre,
    required double largest,
    required double smallest,
    int? wrapAfter,
    int mostRows = 2,
    double gap = 84,
  }) {
    final wraps = wrapAfter != null && pedals.length > wrapAfter;
    final count = wraps
        ? math.min(mostRows, (pedals.length / wrapAfter).ceil())
        : 1;
    final cut = (pedals.length / count).ceil();
    final lines = [
      for (var i = 0; i < count; i++)
        pedals.sublist(
          math.min(i * cut, pedals.length),
          math.min((i + 1) * cut, pedals.length),
        ),
    ];
    final (wrapped, stands) = _rowsOf(count);
    double body(BoardPedalSize pedal) => 1 - 2 * boardEdge(pedal.kind);
    double unit(List<BoardPedalSize> line) => line.fold(
      0,
      (sum, pedal) => sum + 450 * boardFaceScale(pedal.kind) * body(pedal),
    );
    double room(int line) =>
        right -
        left -
        (line == lines.length - 1 ? addSize : 0) -
        gap * lines[line].length;
    var scale = wraps ? math.min(largest, wrapped) : largest;
    for (final (i, line) in lines.indexed) {
      if (line.isNotEmpty) scale = math.min(scale, room(i) / unit(line));
    }
    var over = 0.0;
    if (scale < smallest) {
      scale = smallest;
      for (final (i, line) in lines.indexed) {
        over = math.max(over, unit(line) * scale - room(i));
      }
    }
    final places = <BoardPlace>[];
    var addX = 0.0;
    var addY = centre;
    for (final (row, line) in lines.indexed) {
      final last = row == lines.length - 1;
      final wide =
          unit(line) * scale +
          gap * (line.length - (last ? 0 : 1)) +
          (last && pedals.isNotEmpty ? addSize : 0);
      final y = wraps ? stands[row] : centre;
      var x = wraps || over > 0 ? left : left + (right - left - wide) / 2;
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
        x += width * body(pedal) + gap;
      }
      addX = x;
      addY = y;
    }
    return BoardSection._(
      left: left,
      right: right,
      centre: centre,
      places: places,
      addX: pedals.isEmpty ? left + (right - left) / 2 - addSize / 2 : addX,
      addY: addY,
      over: over,
      rows: lines.length,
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
      addX: fold.center.dx - addSize / 2,
      addY: fold.center.dy,
      over: 0,
      rows: rows,
      fold: fold,
    );
  }

  /// The side of the button that adds a pedal.
  static const double addSize = 104;

  /// The largest scale of a pedal in two rows, and the line each stands on.
  static const _twoRows = (0.42, [296.0, 668.0]);

  /// The same for three rows.
  static const _threeRows = (0.26, [262.0, 487.0, 712.0]);

  static (double, List<double>) _rowsOf(int count) =>
      count == 3 ? _threeRows : _twoRows;

  /// The line a cable crosses on to reach [row] from the one above.
  double crossing(int row) {
    final (_, stands) = _rowsOf(rows);
    return (stands[row - 1] + stands[row]) / 2 + 5;
  }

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

  /// How much wider the row is than its room.
  final double over;

  /// How many rows it has.
  final int rows;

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
  /// the pedal [lifted]. [x] is on the row as it is laid out.
  int indexAt(double x, double y, {required String lifted}) {
    // Into a case it goes behind the others.
    if (fold != null) return places.where((each) => each.id != lifted).length;
    final row = switch (rows) {
      2 => y > 482 ? 1 : 0,
      3 =>
        y > 600
            ? 2
            : y > 375
            ? 1
            : 0,
      _ => 0,
    };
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
