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
  /// The cables, end to end, by how thick they are in sixteenths.
  final Map<int, Path> paths = {};

  /// The cable that carries the other inputs from their box, or empty.
  final Path loom = Path();

  /// Whether [loom] carries one input, and is a cable like any other.
  bool loomIsCable = false;

  /// The middle of the label on [loom].
  Offset loomLabel = Offset.zero;

  /// The deck [loom] passes under, or null while it shows from end to end.
  Rect? over;

  final List<void Function(Canvas canvas, SoundBoardPalette soundBoardPalette)>
  _metal = [];

  /// The stretches between pedals.
  final List<CableGap> gaps = [];

  /// Empties it for the next frame.
  void clear() {
    paths.clear();
    loom.reset();
    over = null;
    _metal.clear();
    gaps.clear();
  }

  /// Where a cable [weight] thick goes: nowhere when it has gone.
  Path _of(double weight) => weight < 0.06
      ? Path()
      : paths.putIfAbsent((weight * 16).round().clamp(1, 16), Path.new);

  /// Runs a cable from [a] to [b], its middle hanging by [slack]. [weight] is
  /// how thick it is, where 1 is its own size.
  void run(CableEnd a, CableEnd b, Offset slack, {double weight = 1}) {
    final from = a.toward + slack;
    final to = b.toward + slack;
    _of(weight)
      ..moveTo(a.at.dx, a.at.dy)
      ..cubicTo(from.dx, from.dy, to.dx, to.dy, b.at.dx, b.at.dy);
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
  /// into the junction over [to], or down into it when not [up].
  void loomEnds(Offset from, Offset to, {required bool up}) => _metal.add((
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
      Rect.fromLTWH(to.dx - 17, to.dy - (up ? 18 : -2), 34, 16),
      4,
      soundBoardPalette.plug,
      _plugStops,
      edge: soundBoardPalette.softEdge,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(to.dx - 14, to.dy - (up ? 4 : 14), 28, 18),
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

/// Draws the thick cable of [cables], or the thin one there is instead when it
/// carries a single input.
class BoardLoomPainter extends CustomPainter {
  /// Creates a [BoardLoomPainter] that redraws with [motion].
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
    if (cables.loomIsCable) {
      _drawCable(
        canvas,
        cables.loom,
        motion.value('weight', or: 100) / 100,
        soundBoardPalette,
      );
      return;
    }
    _stroke(
      canvas,
      cables.loom.shift(const Offset(0, 12)),
      soundBoardPalette.cableShadow,
      32,
    );
    _stroke(canvas, cables.loom, soundBoardPalette.cableEdge, 30);
    _stroke(canvas, cables.loom, soundBoardPalette.loom, 25);
  }

  @override
  bool shouldRepaint(BoardLoomPainter oldDelegate) =>
      oldDelegate.cables != cables ||
      oldDelegate.motion != motion ||
      oldDelegate.soundBoardPalette != soundBoardPalette;
}

void _stroke(Canvas canvas, Path path, Color color, double width) =>
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = width
        ..color = color,
    );

void _drawCable(
  Canvas canvas,
  Path path,
  double weight,
  SoundBoardPalette palette,
) {
  _stroke(
    canvas,
    path.shift(const Offset(0, 12) * weight),
    palette.cableShadow,
    20 * weight,
  );
  _stroke(canvas, path, palette.cableEdge, 17 * weight);
  _stroke(canvas, path, palette.cable, 13 * weight);
  _stroke(
    canvas,
    path.shift(const Offset(0, -2.5) * weight),
    palette.cableShine,
    3 * weight,
  );
}

/// Draws the cables under the light that travels along them.
class BoardCablePainter extends CustomPainter {
  /// Creates a [BoardCablePainter] that redraws with [motion].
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
    for (final MapEntry(key: sixteenths, value: path) in cables.paths.entries) {
      _drawCable(canvas, path, sixteenths / 16, soundBoardPalette);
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
    void light(Path path, Color color, double width, [double weight = 1]) {
      // Shorter and closer on a thin cable.
      final dash = _dash * weight;
      final period = _period * weight;
      final dashes = Path();
      for (final metric in path.computeMetrics()) {
        for (
          var at = phase.value * period - dash;
          at < metric.length;
          at += period
        ) {
          dashes.addPath(
            metric.extractPath(math.max(0, at), at + dash),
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

    final signal = soundBoardPalette.signal.withValues(alpha: 0.8);
    double wide(double weight) => math.max(4 * weight, 2.8);
    canvas.save();
    if (cables.over case final deck?) {
      canvas.clipRect(deck, clipOp: ui.ClipOp.difference);
    }
    if (cables.loomIsCable) {
      final weight = motion.value('weight', or: 100) / 100;
      light(cables.loom, signal, wide(weight), weight);
    } else {
      light(cables.loom, signal.withValues(alpha: 0.45), 4);
    }
    canvas.restore();
    for (final MapEntry(key: sixteenths, value: path) in cables.paths.entries) {
      final weight = sixteenths / 16;
      light(path, signal, wide(weight), weight);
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
/// With [fromHole], [source] is a hole of the deck. [thin] is how far the board
/// is on its way to a deck, and [weight] how thick its cables are.
Offset laySection(
  BoardCables cables,
  BoardMotion motion, {
  required String key,
  required int index,
  required BoardSection section,
  required Offset source,
  required bool fromHole,
  required String? lifted,
  required bool firstAlone,
  required double thin,
  required double weight,
}) {
  CableEnd down(Offset at, double by) => (at: at, toward: at.translate(0, by));
  double mix(double floor, double deck) => floor + (deck - floor) * thin;
  final id = '$key:$index';
  var out = source;
  BoardMote? before;
  var row = 0;
  // How large plugs, and the bends beside them, are here.
  var bend = 1.0;
  for (final (i, place) in section.places.indexed) {
    final mote = motion.motes[place.id];
    if (mote == null || mote.leaving || place.id == lifted) continue;
    final into = mote.jack(right: false, thin: thin);
    // A pedal on the way grows from its own size.
    final size =
        mote.scale / boardFaceScale(place.kind, deck: section.rows.isNotEmpty);
    final k = mix((size / 0.52).clamp(0.72, 1.1), boardPlugScale(size));
    bend = mix(1, k / 0.5);
    final at = cables.plug(into, right: false, scale: k);
    // The cable at a hole is gone while its pedal is elsewhere: it would cross
    // all that is between them.
    double near(BoardMote mote) =>
        weight * (1 - (mote.astray / 150).clamp(0.0, 1.0));
    void rise(Offset hole, String name) => cables.run(
      (at: hole, toward: hole.translate(10 * bend, 6 * bend)),
      down(at, 26 * bend),
      motion.swing('$id:$name', hole, at),
      weight: near(mote),
    );
    if (before == null && fromHole) {
      rise(source, 's');
    } else if (before == null) {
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
    } else if (place.row != row) {
      final into = motion.holeAt(section.rows[row], down: true);
      cables.run(
        down(out, 26 * bend),
        (at: into, toward: into.translate(-10 * bend, 6 * bend)),
        motion.swing('$id:d$row', out, into),
        weight: near(before),
      );
      rise(
        motion.holeAt(section.rows[place.row], down: false),
        'u${place.row}',
      );
    } else {
      final far = (at.dx - out.dx).abs();
      final hang = mix(
        math.min(110, 40 + far * 0.42),
        math.min(90, 24 + far * 0.3) * bend,
      );
      cables.run(
        down(out, hang),
        down(at, hang),
        motion.swing('$id:p$i', out, at),
        weight: weight,
      );
      final touch = mix(1, k / 0.5);
      cables.gaps.add((
        section: index,
        at: i,
        area: Rect.fromLTWH(
          (out.dx + at.dx) / 2 - 46 * touch,
          into.dy - 40 * touch,
          92 * touch,
          170 * touch,
        ),
      ));
    }
    out = cables.plug(
      mote.jack(right: true, thin: thin),
      right: true,
      scale: k,
    );
    before = mote;
    row = place.row;
  }
  // The button is alone in the last row.
  if (before != null && section.rows.length - 1 > row) {
    final into = motion.holeAt(section.rows[row], down: true);
    cables.run(
      down(out, 26 * bend),
      (at: into, toward: into.translate(-10 * bend, 6 * bend)),
      motion.swing('$id:d$row', out, into),
      weight: weight,
    );
    out = motion.holeAt(section.rows.last, down: false);
    before = null;
  }
  final width = firstAlone ? 300.0 : motion.addSizeAt(index, section);
  final add = motion.addAt(index, section);
  final left = firstAlone
      ? (section.left + section.right) / 2 - width / 2
      : add.dx;
  final into = Offset(left + 4, add.dy);
  final swing = motion.swing('$id:e', out, into);
  if (before != null) {
    cables.run(
      down(out, math.max(30 * bend, (into.dy - out.dy) * 0.8)),
      (
        at: into,
        toward: Offset(
          left - math.max(26 * bend, (left - out.dx) * 0.6),
          into.dy + 6,
        ),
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
      weight: weight,
    );
  }
  return Offset(left + width - 4, add.dy);
}
