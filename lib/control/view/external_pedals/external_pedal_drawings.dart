import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/control/view/external_pedals/external_pedal_parts.dart';
import 'package:segno/theme/pedal_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// How a footswitch of a drawn pedal looks.
enum SwitchLook {
  /// At rest.
  idle,

  /// Held down: filled white.
  pressed,

  /// The one to step on, or the one picked: a dashed ring around it.
  marked,
}

/// The expression pedal as the boards draw it (`ext_art.py`, `expr`): a base
/// and a treadle with grip lines, tipped to where the pedal is. The board's
/// canvas is 380 × 130.
class ExpressionPedalDrawing extends StatelessWidget {
  /// Creates an [ExpressionPedalDrawing] [width] wide.
  const new({required this.width, this.position, super.key});

  /// The drawing's width; its height follows at the board's proportion.
  final double width;

  /// Where the pedal is, 0 at the heel to 1 at the toe, or null when it
  /// reports nothing: the treadle lies level.
  final double? position;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: width * 130 / 380,
    child: CustomPaint(
      painter: _ExpressionPainter(
        (position ?? 0.5).clamp(0.0, 1.0),
        stagePalette: context.stagePalette,
        pedalBoardPalette: context.pedalBoardPalette,
      ),
    ),
  );
}

class _ExpressionPainter extends CustomPainter {
  const new(
    this.position, {
    required this.stagePalette,
    required this.pedalBoardPalette,
  });

  final StagePalette stagePalette;

  final PedalBoardPalette pedalBoardPalette;

  final double position;

  /// The treadle's whole swing, heel to toe: the boards tip it 3.6° at
  /// 64 % and 7.8° at 80 %.
  static const double _swing = 26 * math.pi / 180;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = stagePalette.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeJoin = StrokeJoin.round;
    final grip = Paint()
      ..color = pedalBoardPalette.stroke
      ..strokeWidth = 2;
    const pivot = Offset(200, 168);
    canvas
      ..scale(size.width / 380)
      ..translate(0, -86)
      ..drawRRect(
        RRect.fromLTRBR(20, 172, 360, 202, const Radius.circular(10)),
        line,
      )
      ..drawPath(
        Path()
          ..moveTo(180, 172)
          ..lineTo(pivot.dx, pivot.dy)
          ..lineTo(220, 172),
        line,
      )
      ..save()
      ..translate(pivot.dx, pivot.dy)
      ..rotate((position - 0.5) * _swing)
      ..translate(-pivot.dx, -pivot.dy);
    final treadle = RRect.fromLTRBR(
      30,
      140,
      360,
      160,
      const Radius.circular(8),
    );
    canvas
      ..drawRRect(treadle, Paint()..color = pedalBoardPalette.sheet)
      ..drawRRect(treadle, line);
    for (var x = 150.0; x <= 326; x += 16) {
      canvas.drawLine(Offset(x, 146), Offset(x, 154), grip);
    }
    canvas
      ..restore()
      ..drawCircle(pivot, 5, Paint()..color = stagePalette.ink);
  }

  @override
  bool shouldRepaint(_ExpressionPainter oldDelegate) =>
      oldDelegate.position != position ||
      oldDelegate.stagePalette != stagePalette ||
      oldDelegate.pedalBoardPalette != pedalBoardPalette;
}

/// A footswitch box with one or two switches, each named under it
/// (`ext_art.py`, `single` and `dual`). The board's canvas is 380 × 196 for
/// two switches; one switch takes the half of it.
class SwitchPedalDrawing extends StatelessWidget {
  /// Creates a [SwitchPedalDrawing].
  const new({
    required this.looks,
    required this.labels,
    this.scale = 1,
    super.key,
  });

  /// How each switch looks, left to right: one or two.
  final List<SwitchLook> looks;

  /// The words under each switch, or empty for none.
  final List<String> labels;

  /// The drawing's size against the board's canvas.
  final double scale;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: (60 + 160 * looks.length) * scale,
    height: 196 * scale,
    child: CustomPaint(
      painter: _SwitchBoxPainter(scale, stagePalette: context.stagePalette),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (final (index, look) in looks.indexed)
            Positioned(
              left: (110 + 160 * index - 64) * scale,
              top: (92 - 64) * scale,
              width: 128 * scale,
              height: 128 * scale,
              child: CustomPaint(
                key: Key('switch_drawing_$index'),
                painter: _FootswitchPainter(
                  look,
                  scale,
                  stagePalette: context.stagePalette,
                  pedalBoardPalette: context.pedalBoardPalette,
                ),
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 160),
                  opacity: look == SwitchLook.marked ? 1 : 0,
                  child: CustomPaint(
                    painter: _MarkPainter(
                      scale,
                      stagePalette: context.stagePalette,
                    ),
                  ),
                ),
              ),
            ),
          // Each name centred under its switch, free to be wider than it.
          for (final (index, label) in labels.indexed)
            Positioned(
              left: (110 + 160 * index - 80) * scale,
              width: 160 * scale,
              top: 176 * scale,
              child: BoardSwap(
                alignment: Alignment.topCenter,
                child: BoardText(
                  label,
                  key: ValueKey(label),
                  size: 18 * scale,
                  weight: FontWeight.w800,
                  spacing: 1.6 * scale,
                  height: 1.2,
                  align: TextAlign.center,
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

/// The box around the switches.
class _SwitchBoxPainter extends CustomPainter {
  const new(this.scale, {required this.stagePalette});

  final StagePalette stagePalette;

  final double scale;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRRect(
    RRect.fromLTRBR(
      20 * scale,
      14 * scale,
      size.width - 20 * scale,
      170 * scale,
      Radius.circular(22 * scale),
    ),
    Paint()
      ..color = stagePalette.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3 * scale,
  );

  @override
  bool shouldRepaint(_SwitchBoxPainter oldDelegate) =>
      oldDelegate.scale != scale || oldDelegate.stagePalette != stagePalette;
}

class _FootswitchPainter extends CustomPainter {
  const new(
    this.look,
    this.scale, {
    required this.stagePalette,
    required this.pedalBoardPalette,
  });

  final StagePalette stagePalette;

  final PedalBoardPalette pedalBoardPalette;

  final SwitchLook look;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero) / scale;
    final pressed = look == SwitchLook.pressed;
    final ink = Paint()
      ..color = stagePalette.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    canvas
      ..scale(scale)
      ..drawCircle(
        centre,
        44,
        Paint()..color = pressed ? stagePalette.ink : pedalBoardPalette.sheet,
      )
      ..drawCircle(centre, 44, ink)
      ..drawCircle(
        centre,
        30,
        Paint()
          ..color = pressed ? stagePalette.band : pedalBoardPalette.stroke
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
  }

  @override
  bool shouldRepaint(_FootswitchPainter oldDelegate) =>
      oldDelegate.look != look ||
      oldDelegate.scale != scale ||
      oldDelegate.stagePalette != stagePalette ||
      oldDelegate.pedalBoardPalette != pedalBoardPalette;
}

/// The dashed ring round the switch to step on.
class _MarkPainter extends CustomPainter {
  const new(this.scale, {required this.stagePalette});

  final StagePalette stagePalette;

  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero) / scale;
    final ink = Paint()
      ..color = stagePalette.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    canvas.scale(scale);
    // The board's 6-on, 6-off dashes at radius 62.
    const radius = 62.0;
    const dash = 6 / radius;
    final ring = Rect.fromCircle(center: centre, radius: radius);
    for (var at = 0.0; at < 2 * math.pi; at += dash * 2) {
      canvas.drawArc(ring, at, math.min(dash, 2 * math.pi - at), false, ink);
    }
  }

  @override
  bool shouldRepaint(_MarkPainter oldDelegate) =>
      oldDelegate.scale != scale || oldDelegate.stagePalette != stagePalette;
}

/// The ground the pedal pictures sit on: light a little under the middle,
/// dark at the edges (`radial-gradient(ellipse at 50% 60%)`).
class PedalPictureGround extends StatelessWidget {
  /// Creates a [PedalPictureGround] around [child].
  const new({required this.child, super.key});

  /// The picture.
  final Widget child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _GroundPainter(pedalBoardPalette: context.pedalBoardPalette),
    child: Center(child: child),
  );
}

class _GroundPainter extends CustomPainter {
  const new({required this.pedalBoardPalette});

  final PedalBoardPalette pedalBoardPalette;

  @override
  void paint(Canvas canvas, Size size) {
    const unit = Rect.fromLTRB(-1, -1, 1, 1);
    canvas
      ..save()
      ..clipRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(16)),
      )
      ..drawColor(pedalBoardPalette.pictureEdge, BlendMode.srcOver)
      ..translate(size.width / 2, size.height * 0.6)
      // CSS's farthest-corner ellipse.
      ..scale(size.width / 2 * math.sqrt2, size.height * 0.6 * math.sqrt2)
      ..drawRect(
        unit,
        Paint()
          ..shader = RadialGradient(
            colors: [
              pedalBoardPalette.pictureMiddle,
              pedalBoardPalette.pictureEdge,
            ],
            stops: const [0, 0.7],
          ).createShader(unit),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_GroundPainter oldDelegate) =>
      oldDelegate.pedalBoardPalette != pedalBoardPalette;
}
