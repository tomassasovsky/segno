import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/sound/board/board_layout.dart';
import 'package:segno/looper/view/sound/board/board_motion.dart';
import 'package:segno/theme/sound_board_palette.dart';

/// Where a cable leaves something, and the point it heads for.
typedef CableEnd = ({Offset at, Offset toward});

/// A stretch of cable between two pedals of a section, where a tap adds one.
typedef CableGap = ({int section, int at, Rect area});

/// The cables of a board and the metal on their ends, for one frame.
class BoardCables {
  /// The cables, end to end, by how thick they are in eighths.
  final Map<int, Path> paths = {};

  /// The places large pedals left empty, and how clearly each is marked.
  final List<({Rect rect, double shown})> empty = [];

  /// The thick cable from the box of inputs, or empty.
  final Path loom = Path();

  final List<void Function(Canvas canvas, SoundBoardPalette soundBoardPalette)>
  _metal = [];

  /// The stretches between pedals.
  final List<CableGap> gaps = [];

  /// Empties it for the next frame.
  void clear() {
    paths.clear();
    empty.clear();
    loom.reset();
    _metal.clear();
    gaps.clear();
  }

  /// Where a cable [weight] thick goes: nowhere when it has gone.
  Path _of(double weight) => weight < 0.06
      ? Path()
      : paths.putIfAbsent((weight * 8).round().clamp(1, 8), Path.new);

  /// Runs a cable from [a] to [b], its middle hanging by [slack]. [weight] is
  /// how thick it is, where 1 is its own size.
  void run(CableEnd a, CableEnd b, Offset slack, {double weight = 1}) {
    final from = a.toward + slack;
    final to = b.toward + slack;
    _of(weight)
      ..moveTo(a.at.dx, a.at.dy)
      ..cubicTo(from.dx, from.dy, to.dx, to.dy, b.at.dx, b.at.dy);
  }

  /// Runs a cable from the end of an upper row at [start] round to the start
  /// of the lower one, up into the plug at [to]. It crosses at [floor], between
  /// the two. With [past], it goes down there, clear of a row between them.
  void wrap(
    Offset start,
    Offset to,
    Offset slack, {
    required double floor,
    required double weight,
    double? past,
  }) {
    final bend = 34.0 * weight;
    final turn = 50.0 * weight;
    final sag = (slack.dy * 0.3).clamp(-9.0, 9.0) * weight;
    final path = _of(weight)..moveTo(start.dx, start.dy);
    var from = start;
    if (past != null && past > start.dx) {
      from = Offset(past, start.dy + 24);
      path.cubicTo(
        start.dx,
        start.dy + 18,
        from.dx,
        start.dy + 2,
        from.dx,
        from.dy,
      );
    }
    final fall = floor - from.dy;
    path
      ..cubicTo(
        from.dx,
        from.dy + math.min(60, fall * 0.25),
        from.dx + slack.dx.clamp(-4.0, 30.0),
        floor - math.min(130, fall * 0.55),
        from.dx,
        floor - turn + sag,
      )
      ..quadraticBezierTo(from.dx, floor + sag, from.dx - turn, floor + sag)
      ..lineTo(to.dx + bend + 20 * weight, floor + sag)
      ..quadraticBezierTo(to.dx, floor + sag, to.dx, to.dy);
  }

  /// Runs a cable from the top of a plug at [from], in the large row, up to
  /// [to], in the small row over it, along the line [floor] between them.
  void climb(
    Offset from,
    Offset to, {
    required double floor,
    required double weight,
  }) {
    final way = to.dx < from.dx ? -1.0 : 1.0;
    final turn = math.min(26, (to.dx - from.dx).abs() / 2) * way;
    _of(weight)
      ..moveTo(from.dx, from.dy)
      ..quadraticBezierTo(from.dx, floor, from.dx + turn, floor)
      ..lineTo(to.dx - turn, floor)
      ..quadraticBezierTo(to.dx, floor, to.dx, to.dy);
  }

  /// Puts a plug into the side of something at [at], and answers where its
  /// cable leaves it. [right] is the thing's right side. The cable leaves
  /// downward, or upward when [up]. A thing with no socket of its own gets
  /// one when [socket].
  Offset plug(
    Offset at, {
    required bool right,
    double scale = 1,
    bool up = false,
    bool socket = false,
  }) {
    final k = scale;
    final w = 25 * k;
    final h = 42 * k;
    final x = right ? at.dx + 4 * k : at.dx - 4 * k - w;
    final y = up ? at.dy - h + 12 * k : at.dy - 12 * k;
    final body = Rect.fromLTWH(x, y, w, h);
    final cap = Rect.fromLTWH(x, up ? body.bottom - 9 * k : y, w, 9 * k);
    final boot = Rect.fromLTWH(
      x + w * 0.22,
      up ? y - 12 * k : body.bottom - 2,
      w * 0.56,
      14 * k,
    );
    _metal.add((canvas, soundBoardPalette) {
      if (socket) {
        _metalBox(
          canvas,
          Rect.fromLTWH(at.dx - 2, at.dy - 14, 14, 28),
          3,
          soundBoardPalette.nut,
          _nutStops,
          down: true,
          edge: soundBoardPalette.softEdge,
        );
      }
      canvas
        ..drawRect(
          Rect.fromLTWH(
            right ? at.dx - 3 : at.dx - 6 * k,
            at.dy - 7 * k,
            6 * k + 3,
            14 * k,
          ),
          Paint()..color = soundBoardPalette.pin,
        )
        ..drawRRect(
          RRect.fromRectAndRadius(boot, Radius.circular(3 * k)),
          Paint()..color = soundBoardPalette.boot,
        );
      final rib = Paint()
        ..color = soundBoardPalette.bootRib
        ..strokeWidth = 1.5 * k;
      for (final dy
          in up
              ? [y - 7 * k, y - 3.5 * k]
              : [body.bottom + 4 * k, body.bottom + 8 * k]) {
        canvas.drawLine(
          Offset(x + w * 0.24, dy),
          Offset(x + w * 0.76, dy),
          rib,
        );
      }
      _metalBox(
        canvas,
        body,
        6 * k,
        soundBoardPalette.plug,
        _plugStops,
        edge: soundBoardPalette.plugEdge,
      );
      _metalBox(
        canvas,
        cap,
        4.5 * k,
        soundBoardPalette.plugCap,
        _plugStops,
        edgeWidth: 0.8,
        edge: soundBoardPalette.softEdge,
      );
    });
    return Offset(x + w / 2, up ? y - 9 * k : body.bottom + 9 * k);
  }

  /// The ring a cable comes out of at the edge of the thing at [x], [y].
  void collar(double x, double y) => _metal.add((canvas, soundBoardPalette) {
    _metalBox(
      canvas,
      Rect.fromLTWH(x - 6, y - 13, 24, 26),
      6,
      soundBoardPalette.plug,
      _plugStops,
      edge: null,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(x + 14, y - 8, 10, 16),
        const Radius.circular(3),
      ),
      Paint()..color = soundBoardPalette.boot,
    );
  });

  /// The box where cables meet or split, round [centre].
  void junction(Offset centre, Size size) => _metal.add((
    canvas,
    soundBoardPalette,
  ) {
    _metalBox(
      canvas,
      Rect.fromCenter(center: centre, width: size.width, height: size.height),
      11,
      soundBoardPalette.plug,
      _plugStops,
      edge: soundBoardPalette.deepShadow,
    );
    canvas.drawCircle(centre, 5, Paint()..color = soundBoardPalette.sky);
  });

  /// The ends of the thick cable: out of the box of inputs at [from] and up
  /// into the junction over [to].
  void loomEnds(Offset from, Offset to) => _metal.add((
    canvas,
    soundBoardPalette,
  ) {
    _metalBox(
      canvas,
      Rect.fromCenter(center: from.translate(4, 0), width: 20, height: 44),
      6,
      soundBoardPalette.nut,
      _nutStops,
      down: true,
      edge: soundBoardPalette.softEdge,
    );
    final boot = Paint()..color = soundBoardPalette.boot;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: from.translate(18, 0), width: 16, height: 30),
        const Radius.circular(4),
      ),
      boot,
    );
    _metalBox(
      canvas,
      Rect.fromLTWH(to.dx - 17, to.dy - 18, 34, 16),
      4,
      soundBoardPalette.plug,
      _plugStops,
      edge: soundBoardPalette.softEdge,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(to.dx - 14, to.dy - 4, 28, 18),
        const Radius.circular(5),
      ),
      boot,
    );
  });

  /// The small plug that drops into the pad of track numbers at [at].
  void padPlug(Offset at) => _metal.add((canvas, soundBoardPalette) {
    _metalBox(
      canvas,
      Rect.fromLTWH(at.dx - 19, at.dy + 25, 38, 12),
      3,
      soundBoardPalette.nut,
      _nutStops,
      down: true,
      edge: soundBoardPalette.softEdge,
    );
    canvas.drawRect(
      Rect.fromLTWH(at.dx - 7, at.dy + 21, 14, 6),
      Paint()..color = soundBoardPalette.pin,
    );
    _metalBox(
      canvas,
      Rect.fromLTWH(at.dx - 13, at.dy - 6, 26, 28),
      6,
      soundBoardPalette.plug,
      _plugStops,
      edge: soundBoardPalette.plugEdge,
    );
  });

  static const List<double> _plugStops = [0, 0.3, 1];
  static const List<double> _nutStops = [0, 0.34, 0.35, 0.66, 0.67, 1];
}

void _metalBox(
  Canvas canvas,
  Rect rect,
  double radius,
  List<Color> colors,
  List<double> stops, {
  required Color? edge,
  bool down = false,
  double edgeWidth = 1,
}) {
  final shape = RRect.fromRectAndRadius(rect, Radius.circular(radius));
  canvas.drawRRect(
    shape,
    Paint()
      ..shader = ui.Gradient.linear(
        rect.topLeft,
        down ? rect.bottomLeft : rect.topRight,
        colors,
        stops,
      ),
  );
  if (edge == null) return;
  canvas.drawRRect(
    shape,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = edgeWidth
      ..color = edge,
  );
}

/// Draws a pedal's socket, the threaded half showing, in the box of 30 by 60
/// it fills. [right] is the pedal's right side.
class BoardSocketPainter extends CustomPainter {
  /// Creates a [BoardSocketPainter].
  const new({required this.right, required this.soundBoardPalette});

  final SoundBoardPalette soundBoardPalette;

  /// Whether it is on the right side of the pedal.
  final bool right;

  @override
  void paint(Canvas canvas, Size size) {
    if (right) {
      canvas
        ..translate(size.width, 0)
        ..scale(-1, 1);
    }
    _metalBox(
      canvas,
      const Rect.fromLTWH(1, 7, 16, 46),
      3,
      soundBoardPalette.thread,
      const [0, 0.5, 1],
      down: true,
      edge: null,
    );
    final groove = Paint()
      ..color = soundBoardPalette.softEdge
      ..strokeWidth = 1.6;
    for (final x in const [5.5, 9.5, 13.5]) {
      canvas.drawLine(Offset(x, 8), Offset(x, 52), groove);
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(0, 12, 3.5, 36),
        const Radius.circular(1.5),
      ),
      Paint()..color = soundBoardPalette.socketHole,
    );
    _metalBox(
      canvas,
      const Rect.fromLTWH(16, 1, 14, 58),
      3,
      soundBoardPalette.nut,
      BoardCables._nutStops,
      down: true,
      edge: soundBoardPalette.nutEdge,
    );
    final flat = Paint()
      ..color = soundBoardPalette.nutFlat
      ..strokeWidth = 1.5;
    for (final y in const [20.0, 40.0]) {
      canvas.drawLine(Offset(17, y), Offset(29, y), flat);
    }
  }

  @override
  bool shouldRepaint(BoardSocketPainter oldDelegate) =>
      oldDelegate.right != right ||
      oldDelegate.soundBoardPalette != soundBoardPalette;
}

/// Draws the cables under the light that travels along them.
class BoardCablePainter extends CustomPainter {
  /// Creates a [BoardCablePainter] that redraws with [motion].
  new({
    required this.cables,
    required this.motion,
    required this.soundBoardPalette,
  }) : super(repaint: motion);

  final SoundBoardPalette soundBoardPalette;

  /// What to draw.
  final BoardCables cables;

  /// What moves it.
  final BoardMotion motion;

  @override
  void paint(Canvas canvas, Size size) {
    void stroke(Path path, Color color, double width, [Offset at = .zero]) =>
        canvas.drawPath(
          at == Offset.zero ? path : path.shift(at),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = width
            ..color = color,
        );
    for (final (:rect, :shown) in cables.empty) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(14)),
        Paint()
          ..color = soundBoardPalette.rim.withValues(
            alpha: soundBoardPalette.rim.a * shown,
          ),
      );
    }
    const under = Offset(0, 12);
    stroke(cables.loom, soundBoardPalette.cableShadow, 32, under);
    stroke(cables.loom, soundBoardPalette.cableEdge, 30);
    stroke(cables.loom, soundBoardPalette.loom, 25);
    for (final MapEntry(key: eighths, value: path) in cables.paths.entries) {
      final weight = eighths / 8;
      stroke(path, soundBoardPalette.cableShadow, 20 * weight, under * weight);
      stroke(path, soundBoardPalette.cableEdge, 17 * weight);
      stroke(path, soundBoardPalette.cable, 13 * weight);
      stroke(
        path,
        soundBoardPalette.cableShine,
        3 * weight,
        const Offset(0, -2.5) * weight,
      );
    }
  }

  @override
  bool shouldRepaint(BoardCablePainter oldDelegate) =>
      oldDelegate.cables != cables ||
      oldDelegate.motion != motion ||
      oldDelegate.soundBoardPalette != soundBoardPalette;
}

/// Draws the light that travels along the cables: short dashes, moved on by
/// [phase]. On a layer of its own, as it is the only thing drawn on every
/// frame of a board that is standing still.
class BoardSignalPainter extends CustomPainter {
  /// Creates a [BoardSignalPainter].
  new({
    required this.cables,
    required this.motion,
    required this.phase,
    required this.soundBoardPalette,
  }) : super(repaint: Listenable.merge([motion, phase]));

  final SoundBoardPalette soundBoardPalette;

  /// The cables it travels along.
  final BoardCables cables;

  /// What moves them.
  final BoardMotion motion;

  /// How far along the light is, from 0 to 1 dash.
  final Animation<double> phase;

  static const double _dash = 22;
  static const double _period = 120;

  @override
  void paint(Canvas canvas, Size size) {
    void light(Path path, Color color, double width) {
      final dashes = Path();
      for (final metric in path.computeMetrics()) {
        for (
          var at = phase.value * _period - _dash;
          at < metric.length;
          at += _period
        ) {
          dashes.addPath(
            metric.extractPath(math.max(0, at), at + _dash),
            Offset.zero,
          );
        }
      }
      canvas.drawPath(
        dashes,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = width
          ..color = color,
      );
    }

    light(cables.loom, soundBoardPalette.signal.withValues(alpha: 0.45), 4);
    for (final MapEntry(key: eighths, value: path) in cables.paths.entries) {
      light(path, soundBoardPalette.signal.withValues(alpha: 0.8), eighths / 2);
    }
  }

  @override
  bool shouldRepaint(BoardSignalPainter oldDelegate) =>
      oldDelegate.cables != cables ||
      oldDelegate.phase != phase ||
      oldDelegate.soundBoardPalette != soundBoardPalette;
}

/// Draws the plugs, collars and boxes over the cables.
class BoardMetalPainter extends CustomPainter {
  /// Creates a [BoardMetalPainter] that redraws with [motion].
  new({
    required this.cables,
    required this.motion,
    required this.soundBoardPalette,
  }) : super(repaint: motion);

  /// The colours.
  final SoundBoardPalette soundBoardPalette;

  /// What to draw.
  final BoardCables cables;

  /// What moves it.
  final BoardMotion motion;

  @override
  void paint(Canvas canvas, Size size) {
    for (final draw in cables._metal) {
      draw(canvas, soundBoardPalette);
    }
  }

  @override
  bool shouldRepaint(BoardMetalPainter oldDelegate) =>
      oldDelegate.cables != cables ||
      oldDelegate.motion != motion ||
      oldDelegate.soundBoardPalette != soundBoardPalette;
}

/// Lays the cable of one [section]: from [source] through every pedal still
/// on the board, to the button that adds one. Answers where it leaves the
/// button.
///
/// [key] names the board and the section, so each cable keeps its own swing.
Offset laySection(
  BoardCables cables,
  BoardMotion motion, {
  required String key,
  required int index,
  required BoardSection section,
  required Offset source,
  required String? lifted,
  required bool firstAlone,
}) {
  CableEnd down(Offset at, double by) => (at: at, toward: at.translate(0, by));
  // The cable of a row is as thick as its pedals are large, also on the way.
  // Between small pedals it is thin and straight, with no plugs.
  double grow(BoardMote mote) =>
      section.grown(mote.scale / boardFaceScale(mote.kind));
  final open = section.open;
  if (open != null) cables.empty.add(motion.emptyAt(index));
  final here = [
    for (final (i, place) in section.places.indexed)
      if (motion.motes[place.id] case final mote?
          when !mote.leaving && place.id != lifted)
        (i: i, place: place, mote: mote),
  ];
  var out = source;
  BoardMote? before;
  var grown = 1.0;
  var weight = 1.0;
  var row = 0;
  for (final (n, (:i, :place, :mote)) in here.indexed) {
    final into = mote.jackIn;
    final from = mote.jackOut;
    final above = weight;
    grown = grow(mote);
    weight = 0.4 + 0.6 * grown;
    // The cable between two pedals that go separate ways is gone until they
    // are there: it would cross all that is between them.
    final joined = open == null || before == null
        ? 1.0
        : 1 - ((mote.astray - before.astray).distance / 150).clamp(0.0, 1.0);
    final k =
        (place.scale / boardFaceScale(place.kind) / 0.52).clamp(0.72, 1.1) *
        grown;
    final id = '$key:$index';
    if (before != null && place.row < row) {
      cables.climb(
        out,
        cables.plug(into, right: false, scale: k),
        floor: section.turns[place.row],
        weight: math.min(above, weight) * joined,
      );
    } else if (before != null && place.row != row) {
      final at = cables.plug(into, right: false, scale: k, up: true);
      final over = open != null && row < open && place.row > open;
      cables.wrap(
        out,
        at,
        // One swing for each turn: three rows have two.
        motion.swing('$id:w${place.row}', out, at),
        floor: over || open == null
            ? section.crossing(place.row)
            : section.turns[row],
        weight: math.min(above, weight) * joined,
        past: over ? section.addX + 6 : null,
      );
    } else {
      final at = cables.plug(into, right: false, scale: k);
      if (before == null) {
        cables.run(
          (
            at: out,
            toward: Offset(
              out.dx + math.max(30, (at.dx - out.dx) * 0.75),
              out.dy + 8,
            ),
          ),
          down(at, math.max(40, (out.dy - at.dy) * 0.62)),
          motion.swing('$id:s', out, at),
          weight: weight,
        );
      } else {
        final hang = math.min(110, 40 + (at.dx - out.dx).abs() * 0.42) * grown;
        cables.run(
          down(out, hang),
          down(at, hang),
          motion.swing('$id:p$i', out, at) * grown,
          weight: weight * joined,
        );
        if (!section.isSmall(place)) {
          cables.gaps.add((
            section: index,
            at: i,
            area: Rect.fromLTWH(
              (out.dx + at.dx) / 2 - 46,
              into.dy - 40,
              92,
              170,
            ),
          ));
        }
      }
    }
    out = cables.plug(
      from,
      right: true,
      scale: k,
      // To the small row over it, or the button there.
      up: n + 1 < here.length
          ? here[n + 1].place.row < place.row
          : place.row == open && section.addY < mote.target.y,
    );
    before = mote;
    row = place.row;
  }
  final width = firstAlone ? 300.0 : motion.addSizeAt(index, section);
  final add = motion.addAt(index, section);
  final left = firstAlone
      ? (section.left + section.right) / 2 - width / 2
      : add.dx;
  final into = Offset(left + 4, add.dy);
  final swing = motion.swing('$key:$index:e', out, into);
  if (before != null) {
    cables.run(
      down(
        out,
        into.dy < out.dy && row == open && section.empty != null
            ? (into.dy - out.dy) * 0.8
            : math.max(30, (into.dy - out.dy) * 0.8) * grown,
      ),
      (
        at: into,
        toward: Offset(left - math.max(26, (left - out.dx) * 0.6), into.dy + 6),
      ),
      swing,
      weight: weight,
    );
  } else {
    final reach = math.min(120, (left - out.dx) * 0.45);
    cables.run(
      (at: out, toward: out.translate(reach.toDouble(), 26)),
      (at: into, toward: Offset(left - reach, into.dy + 26)),
      swing,
    );
  }
  return Offset(left + width - 4, add.dy);
}
