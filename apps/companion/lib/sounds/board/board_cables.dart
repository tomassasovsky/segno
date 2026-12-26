import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:companion/sounds/board/board_plan.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// The cables of a [plan] with their plugs. A light in [color] runs along them
/// while [isRunning], as the music does.
///
/// They are a picture: a touch goes through, and a screen reader hears nothing
/// of them.
class const BoardCables({
  required final BoardPlan plan,
  required final Color color,
  required final bool isRunning,
  super.key,
}) extends StatefulWidget {
  @override
  State<BoardCables> createState() => _BoardCablesState();
}

class _BoardCablesState extends State<BoardCables>
    with SingleTickerProviderStateMixin {
  late final AnimationController _light = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );
  late _Drawing _drawing = _Drawing(widget.plan);
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = context.isStill;
    _run();
  }

  @override
  void didUpdateWidget(BoardCables oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.plan != oldWidget.plan) _drawing = _Drawing(widget.plan);
    _run();
  }

  void _run() {
    final runs = widget.isRunning && !_still;
    if (runs && !_light.isAnimating) {
      _light.repeat().ignore();
    } else if (!runs) {
      _light
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _light.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(child: CustomPaint(painter: _CablePainter(_drawing))),
        // Alone on its layer: nothing else on the board moves by itself.
        RepaintBoundary(
          child: CustomPaint(
            painter: _LightPainter(
              _drawing,
              light: _light,
              color: widget.color.withValues(alpha: widget.isRunning ? 1 : .75),
            ),
          ),
        ),
        RepaintBoundary(
          child: CustomPaint(
            painter: _MetalPainter(_drawing, ground: context.colors.card),
          ),
        ),
      ],
    ),
  );
}

/// What the three painters draw of a plan.
class _Drawing {
  new(this.plan) {
    for (final (:from, :to) in plan.cables) {
      cables
        ..moveTo(from.at.dx, from.at.dy)
        ..cubicTo(
          from.toward.dx,
          from.toward.dy,
          to.toward.dx,
          to.toward.dy,
          to.at.dx,
          to.at.dy,
        );
    }
  }

  final BoardPlan plan;
  final Path cables = Path();
}

class const _CablePainter(final _Drawing drawing) extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final width = 9 * drawing.plan.plugScale + 2;
    void line(Color color, double width, [Offset by = Offset.zero]) =>
        canvas.drawPath(
          drawing.cables.shift(by),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = width
            ..color = color,
        );
    line(const Color(0x47000000), width + 3, const Offset(0, 9));
    line(const Color(0xFF08080A), width + 2);
    line(const Color(0xFF3E3F4A), width);
    line(const Color(0x668B8D9B), 1.6, const Offset(-1, -1.5));
  }

  @override
  bool shouldRepaint(_CablePainter oldDelegate) =>
      drawing != oldDelegate.drawing;
}

/// Short dashes far apart, which [light] moves on.
class _LightPainter extends CustomPainter {
  new(this.drawing, {required this.light, required this.color})
    : super(repaint: light);

  static const double _dash = 14;
  static const double _apart = 104;

  final _Drawing drawing;
  final Animation<double> light;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final dashes = Path();
    for (final cable in drawing.cables.computeMetrics()) {
      for (
        var at = (light.value - 1) * _apart;
        at < cable.length;
        at += _apart
      ) {
        if (at + _dash <= 0) continue;
        dashes.addPath(
          cable.extractPath(math.max(0, at), at + _dash),
          Offset.zero,
        );
      }
    }
    canvas.drawPath(
      dashes,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 2.6
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_LightPainter oldDelegate) =>
      drawing != oldDelegate.drawing || color != oldDelegate.color;
}

class const _MetalPainter(final _Drawing drawing, {required final Color ground})
    extends CustomPainter {
  static const List<Color> _sleeve = [
    Color(0xFF8E929C),
    Color(0xFFD9DCE2),
    Color(0xFF6A6E78),
  ];
  static const List<Color> _cap = [
    Color(0xFF747883),
    Color(0xFFF2F3F6),
    Color(0xFF585C66),
  ];
  static const List<double> _acrossStops = [0, .3, 1];
  static const List<Color> _nut = [
    Color(0xFFE9EBEF),
    Color(0xFFA9ADB6),
    Color(0xFFC9CCD3),
    Color(0xFF8D919B),
    Color(0xFF777B85),
    Color(0xFF4A4D55),
  ];
  static const List<double> _nutStops = [0, .34, .35, .66, .67, 1];

  @override
  void paint(Canvas canvas, Size size) {
    final source = drawing.plan.source;
    _box(
      canvas,
      Rect.fromLTWH(source.right - 6, source.center.dy - 9, 15, 18),
      4,
      colors: _sleeve,
    );
    for (final socket in drawing.plan.sockets) {
      _box(canvas, socket, 2, colors: _nut, isNut: true, edge: 1);
    }
    for (final plug in drawing.plan.plugs) {
      _plug(canvas, plug);
    }
  }

  void _plug(Canvas canvas, CablePlug plug) {
    final k = drawing.plan.plugScale;
    final (:at, :isRight) = plug;
    final end = BoardPlan.plugEnd(at, isRight: isRight, scale: k);
    final body = Rect.fromCenter(
      center: Offset(end.dx, at.dy + 9 * k),
      width: 25 * k,
      height: 42 * k,
    );
    canvas
      ..drawRect(
        Rect.fromLTWH(
          at.dx - (isRight ? 3 : 6 * k),
          at.dy - 7 * k,
          6 * k + 3,
          14 * k,
        ),
        Paint()..color = const Color(0xFF7C808A),
      )
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(end.dx - 7 * k, body.bottom - 2, 14 * k, 14 * k),
          Radius.circular(3 * k),
        ),
        Paint()..color = ground,
      );
    final rib = Paint()
      ..color = const Color(0xFF3A3A44)
      ..strokeWidth = 1.5 * k;
    for (final down in [4 * k, 8 * k]) {
      canvas.drawLine(
        Offset(end.dx - 6.5 * k, body.bottom + down),
        Offset(end.dx + 6.5 * k, body.bottom + down),
        rib,
      );
    }
    _box(canvas, body, 6 * k, colors: _sleeve, edge: 1);
    _box(
      canvas,
      Rect.fromLTWH(body.left, body.top, body.width, 9 * k),
      4.5 * k,
      colors: _cap,
      edge: .8,
    );
  }

  /// Something of metal. The light falls on it from the side, on a nut from
  /// above.
  static void _box(
    Canvas canvas,
    Rect rect,
    double corner, {
    required List<Color> colors,
    bool isNut = false,
    double edge = 0,
  }) {
    final shape = RRect.fromRectAndRadius(rect, Radius.circular(corner));
    canvas.drawRRect(
      shape,
      Paint()
        ..shader = ui.Gradient.linear(
          rect.topLeft,
          isNut ? rect.bottomLeft : rect.topRight,
          colors,
          isNut ? _nutStops : _acrossStops,
        ),
    );
    if (edge == 0) return;
    canvas.drawRRect(
      shape,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = edge
        ..color = const Color(0x66000000),
    );
  }

  @override
  bool shouldRepaint(_MetalPainter oldDelegate) =>
      drawing != oldDelegate.drawing || ground != oldDelegate.ground;
}
