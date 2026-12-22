import 'dart:math' as math;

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
  });

  /// Lays [pedals] out from [left] to [right] round the line [centre], as
  /// large as fits up to [largest]. When [smallest] does not fit either, the
  /// row is [over] wide and slides.
  ///
  /// More than [wrapAfter] of them stand in two rows. [gap] is the cable
  /// between two pedals.
  factory lay(
    List<BoardPedalSize> pedals, {
    required double left,
    required double right,
    required double centre,
    required double largest,
    required double smallest,
    int? wrapAfter,
    double gap = 84,
  }) {
    final wraps = wrapAfter != null && pedals.length > wrapAfter;
    final cut = wraps ? (pedals.length / 2).ceil() : pedals.length;
    final lines = [pedals.sublist(0, cut), if (wraps) pedals.sublist(cut)];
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
    var scale = wraps ? math.min(largest, _wrappedScale) : largest;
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
      final y = wraps ? (row == 0 ? 296.0 : 668.0) : centre;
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

  /// The side of the button that adds a pedal.
  static const double addSize = 104;

  /// The largest scale of a pedal in two rows.
  static const double _wrappedScale = 0.42;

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
    final row = rows == 2 && y > 482 ? 1 : 0;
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
