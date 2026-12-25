import 'dart:math' as math;
import 'dart:ui';

import 'package:segno/looper/view/fx/stomp/fx_stomp_spec.dart';

/// One pedal to place: its identity on the board and the face it has.
typedef BoardPedalSize = ({String id, FxStompFaceKind kind});

/// The share of a face's width left of its body, where its socket stands out.
double boardBodyInset(FxStompFaceKind kind) => switch (kind) {
  FxStompFaceKind.treadle ||
  FxStompFaceKind.rocker ||
  FxStompFaceKind.dial => 0.053,
  FxStompFaceKind.module => 0.089,
  FxStompFaceKind.box || FxStompFaceKind.window => 0.067,
};

/// The share of a face's width outside its sockets. Below zero where they
/// reach past the picture.
double boardEdge(FxStompFaceKind kind) => boardBodyInset(kind) - 0.058;

/// A tall face is drawn smaller, so a row of pedals looks even. On a [deck]
/// the tallest is smaller still, or it would hold back all the others.
double boardFaceScale(FxStompFaceKind kind, {bool deck = false}) =>
    switch (kind) {
      FxStompFaceKind.module => deck ? 0.7 : 0.82,
      FxStompFaceKind.rocker => 0.92,
      FxStompFaceKind.window => 0.94,
      FxStompFaceKind.treadle ||
      FxStompFaceKind.box ||
      FxStompFaceKind.dial => 1,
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
  FxStompFaceKind.box || FxStompFaceKind.dial => 0.72,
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

  /// The left of its picture.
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

/// The board that slides in under pedals too many for one line: where it lies.
enum BoardDeck {
  /// Under everything on one cable, or under two inputs and what they share.
  whole(Rect.fromLTRB(284, 128, 1508, 852)),

  /// Under the pedals of the input that is open.
  own(Rect.fromLTRB(276, 164, 1286, 852)),

  /// Under the pedals every input shares.
  shared(Rect.fromLTRB(530, 164, 1508, 852));

  new(this.rect);

  /// Where it lies.
  final Rect rect;

  /// The band of row [row] of [rows].
  Rect band(int row, int rows) {
    final high = (rect.height - 12) / rows;
    return Rect.fromLTWH(
      rect.left,
      rect.top + 6 + row * high,
      rect.width,
      high,
    );
  }
}

/// One row of pedals on a [BoardDeck]: its band, the line its sockets are on,
/// and the holes a cable comes up through at its left and goes down through at
/// its right.
class const BoardRow({
  /// The deck, and which of its rows this is.
  required final BoardDeck deck,

  /// See [deck].
  required final int index,

  /// The stretch of the deck it has.
  required final Rect band,

  /// The line its sockets are on.
  required final double jack,

  /// How far under that line its holes are.
  required final double drop,
}) {
  /// The line its holes are on.
  double get hole => jack + drop;
}

/// How large a plug is on a deck whose pedals are at [scale].
double boardPlugScale(double scale) => (scale * 1.55).clamp(0.26, 0.5);

/// A run of pedals on one cable, laid out between two edges.
class BoardSection {
  const new _({
    required this.left,
    required this.right,
    required this.centre,
    required this.places,
    required this.addX,
    required this.addY,
    required this.scale,
    this.addSize = 104,
    this.rows = const [],
    this.fold,
  });

  /// Lays [pedals] out in one line from [left] to [right] round the line
  /// [centre], as large as fits up to [largest]. [gap] is the cable between
  /// two pedals.
  factory lay(
    List<BoardPedalSize> pedals, {
    required double left,
    required double right,
    required double centre,
    required double largest,
    double gap = 84,
  }) {
    const addSize = 104.0;
    double body(BoardPedalSize pedal) => 1 - 2 * boardEdge(pedal.kind);
    final unit = pedals.fold<double>(
      0,
      (sum, pedal) => sum + 450 * boardFaceScale(pedal.kind) * body(pedal),
    );
    final cables = gap * pedals.length;
    final scale = pedals.isEmpty
        ? largest
        : math.min(largest, (right - left - addSize - cables) / unit);
    final wide = unit * scale + (pedals.isEmpty ? 0 : cables + addSize);
    final places = <BoardPlace>[];
    var x = left + (right - left - wide) / 2;
    for (final pedal in pedals) {
      final own = scale * boardFaceScale(pedal.kind);
      final width = pedal.kind.size.width * own;
      places.add(
        BoardPlace(
          id: pedal.id,
          kind: pedal.kind,
          x: x - width * boardEdge(pedal.kind),
          y: centre - pedal.kind.size.height * own / 2,
          scale: own,
          row: 0,
        ),
      );
      x += width * body(pedal) + gap;
    }
    return BoardSection._(
      left: left,
      right: right,
      centre: centre,
      places: places,
      addX: pedals.isEmpty ? left + (right - left) / 2 - addSize / 2 : x,
      addY: centre,
      scale: scale,
    );
  }

  /// Packs [pedals] in [count] rows of the [of] rows of [deck], from [first],
  /// read like a page, each pedal as wide as it needs, as large as fits up to
  /// [largest].
  factory _packed(
    List<BoardPedalSize> pedals, {
    required BoardDeck deck,
    required int of,
    int first = 0,
    int count = 1,
    double largest = double.infinity,
  }) {
    final bands = [
      for (var row = 0; row < count; row++) deck.band(first + row, of),
    ];
    final fit = _Fit(pedals, width: bands.first.width - 2 * _side);
    final high = bands.first.height;
    final addSize = _addOn(high);
    final scale = math.min(
      largest,
      fit.largest(rows: bands.length, high: high),
    );
    final lines = fit.lines(scale, rows: bands.length, addSize: addSize);
    final least = _gap(scale);
    var gap = _loosest;
    double loose(List<BoardPedalSize> line, {required bool last}) {
      final gaps = line.length - (last ? 0 : 1);
      if (gaps < 1) return least;
      final used = line.fold<double>(
        last ? addSize : 0,
        (sum, pedal) => sum + _bodyOn(pedal.kind) * scale,
      );
      return math.max(least, (fit.width - used) / gaps);
    }

    final places = <BoardPlace>[];
    final rows = <BoardRow>[];
    var addX = 0.0;
    for (final (row, band) in bands.indexed) {
      final line = row < lines.length ? lines[row] : const <BoardPedalSize>[];
      final last = row == bands.length - 1;
      final jack = band.top + (high - fit.tall * scale) / 2 + fit.above * scale;
      rows.add(
        BoardRow(
          deck: deck,
          index: first + row,
          band: band,
          jack: jack,
          drop: 104 * boardPlugScale(scale),
        ),
      );
      final own = loose(line, last: last);
      // Every full row goes from edge to edge, and the last one is no looser.
      final apart = last ? math.min(gap, own) : own;
      gap = math.min(gap, own);
      var x = band.left + _side;
      for (final pedal in line) {
        final size = scale * boardFaceScale(pedal.kind, deck: true);
        final width = pedal.kind.size.width * size;
        places.add(
          BoardPlace(
            id: pedal.id,
            kind: pedal.kind,
            x: x - width * boardBodyInset(pedal.kind),
            y: jack - boardJackY(pedal.kind) * size,
            scale: size,
            row: row,
          ),
        );
        x += _bodyOn(pedal.kind) * scale + apart;
      }
      addX = x;
    }
    return BoardSection._(
      left: bands.first.left,
      right: bands.first.right,
      centre: (bands.first.top + bands.last.bottom) / 2,
      places: places,
      addX: addX,
      addY: bands.last.center.dy,
      addSize: addSize,
      scale: scale,
      rows: rows,
    );
  }

  /// Packs [pedals] on [deck], in as many rows as show them largest.
  factory packed(List<BoardPedalSize> pedals, {required BoardDeck deck}) {
    final fit = _Fit(pedals, width: deck.rect.width - 2 * _side);
    var rows = 1;
    var best = 0.0;
    for (var tried = 1; tried <= pedals.length; tried++) {
      final high = deck.band(0, tried).height;
      if (high < _leastRow) break;
      final scale = fit.largest(rows: tried, high: high);
      if (scale > best) (rows, best) = (tried, scale);
    }
    return BoardSection._packed(pedals, deck: deck, of: rows, count: rows);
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
      addX: fold.center.dx - 52,
      addY: fold.center.dy,
      scale: high / 662,
      fold: fold,
    );
  }

  /// Puts each of [runs] in a row of its own on [deck], all at one size.
  static List<BoardSection> packedRows(
    List<List<BoardPedalSize>> runs, {
    required BoardDeck deck,
  }) {
    List<BoardSection> at(double largest) => [
      for (final (row, run) in runs.indexed)
        BoardSection._packed(
          run,
          deck: deck,
          of: runs.length,
          first: row,
          largest: largest,
        ),
    ];
    return at(
      at(double.infinity).map((section) => section.scale).reduce(math.min),
    );
  }

  /// From the edge of a deck to its pedals, where the holes are.
  static const double _side = 50;

  /// The lowest a row is worth having.
  static const double _leastRow = 84;

  /// The longest cable between two pedals of a row that is not full.
  static const double _loosest = 96;

  /// The cable two pedals need between them.
  static double _gap(double scale) => 66 * boardPlugScale(scale);

  /// The button that adds, in a row [high].
  static double _addOn(double high) => math.min(88, high - 24);

  static double _bodyOn(FxStompFaceKind kind) =>
      kind.size.width *
      boardFaceScale(kind, deck: true) *
      (1 - 2 * boardBodyInset(kind));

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

  /// How large its pedals are, before each face's own share.
  final double scale;

  /// Its rows on a deck, or none while it is one line on the floor.
  final List<BoardRow> rows;

  /// The case its pedals are folded into, or null while they stand on the
  /// board.
  final Rect? fold;

  /// How far [x], [y] is outside the section.
  double distance(double x, double y) {
    double outside(double at, double from, double to) =>
        math.max(0, math.max(from - at, at - to));
    final top = rows.firstOrNull?.band.top ?? centre;
    final bottom = rows.lastOrNull?.band.bottom ?? centre;
    return Offset(outside(x, left, right), outside(y, top, bottom)).distance;
  }

  /// Where in the order a pedal let go at [x], [y] would stand, not counting
  /// the pedal [lifted].
  int indexAt(double x, double y, {required String lifted}) {
    // Into a case it goes behind the others.
    if (fold != null) return places.where((each) => each.id != lifted).length;
    final row = rows.isEmpty
        ? 0
        : math.max(0, rows.lastIndexWhere((each) => y >= each.band.top));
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

/// How pedals fill rows [width] wide.
class _Fit {
  new(this.pedals, {required this.width});

  final List<BoardPedalSize> pedals;
  final double width;

  double _most(double Function(FxStompFaceKind kind) of) => pedals.isEmpty
      ? of(FxStompFaceKind.treadle)
      : pedals.map((pedal) => of(pedal.kind)).reduce(math.max);

  /// How far the pedals reach over the line of their sockets, at full size.
  late final double above = _most(
    (kind) => boardJackY(kind) * boardFaceScale(kind, deck: true),
  );

  /// How high a row of them is, at full size.
  late final double tall =
      above +
      _most(
        (kind) =>
            (kind.size.height - boardJackY(kind)) *
            boardFaceScale(kind, deck: true),
      );

  /// The rows the pedals fill at [scale], each up to [wide], with a last thing
  /// [addSize] wide after them.
  List<List<BoardPedalSize>> _fill(double scale, double wide, double addSize) {
    final gap = BoardSection._gap(scale);
    final lines = <List<BoardPedalSize>>[[]];
    var at = 0.0;
    for (final pedal in pedals) {
      final own = BoardSection._bodyOn(pedal.kind) * scale;
      if (lines.last.isNotEmpty && at + own > wide) {
        lines.add([]);
        at = 0;
      }
      lines.last.add(pedal);
      at += own + gap;
    }
    if (lines.last.isNotEmpty && at + addSize > wide) lines.add([]);
    return lines;
  }

  /// The largest scale at which [rows] rows, each [high], hold them all.
  double largest({required int rows, required double high}) {
    final addSize = BoardSection._addOn(high);
    bool holds(double scale) =>
        _fill(scale, width, addSize).length <= rows &&
        pedals.every(
          (pedal) => BoardSection._bodyOn(pedal.kind) * scale <= width,
        );
    final most = (high - 14) / tall;
    if (holds(most)) return most;
    var (low, over) = (0.0, most);
    for (var i = 0; i < 16; i++) {
      final middle = (low + over) / 2;
      holds(middle) ? low = middle : over = middle;
    }
    return low;
  }

  /// The rows the pedals stand in at [scale]: about as many in each, the last
  /// with room for the button that adds.
  List<List<BoardPedalSize>> lines(
    double scale, {
    required int rows,
    required double addSize,
  }) {
    // The button counts as a pedal here, so its row is not the longest.
    final as = math.max(addSize, 402 * scale);
    if (_fill(scale, width, as).length > rows) {
      return _fill(scale, width, addSize);
    }
    var (low, over) = (0.0, width);
    for (var i = 0; i < 16; i++) {
      final middle = (low + over) / 2;
      _fill(scale, middle, as).length <= rows ? over = middle : low = middle;
    }
    return _fill(scale, over, as);
  }
}
