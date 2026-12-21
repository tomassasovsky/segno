import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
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

/// The expression pedal as the boards draw it: a base and a treadle tipped
/// toward the heel, with grip lines (`ext_art.py`, `expr`).
class ExpressionPedalDrawing extends StatelessWidget {
  /// Creates an [ExpressionPedalDrawing] [width] wide.
  const new({required this.width, super.key});

  /// The drawing's width; its height follows at the board's proportion.
  final double width;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: width * 0.27,
    child: const CustomPaint(painter: _ExpressionPainter()),
  );
}

class _ExpressionPainter extends CustomPainter {
  const new();

  @override
  void paint(Canvas canvas, Size size) {
    final unit = size.width / 380;
    final line = Paint()
      ..color = StagePalette.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3 * unit;
    final grip = Paint()
      ..color = PedalBoardPalette.stroke
      ..strokeWidth = 2 * unit;
    // The base along the bottom.
    canvas
      ..drawRRect(
        RRect.fromLTRBR(
          1.5 * unit,
          size.height - 36 * unit,
          size.width - 1.5 * unit,
          size.height - 1.5 * unit,
          Radius.circular(10 * unit),
        ),
        line,
      )
      // The treadle, raised at the heel (left), resting at the toe.
      ..save()
      ..translate(14 * unit, 10 * unit)
      ..rotate(4.5 * math.pi / 180);
    final treadle = RRect.fromLTRBR(
      0,
      0,
      366 * unit,
      24 * unit,
      Radius.circular(9 * unit),
    );
    canvas.drawRRect(treadle, line);
    for (var i = 0; i < 12; i++) {
      final x = (132 + i * 18) * unit;
      canvas.drawLine(Offset(x, 14 * unit), Offset(x, 20 * unit), grip);
    }
    canvas
      ..restore()
      // The pivot.
      ..drawCircle(
        Offset(size.width * 0.52, size.height - 38 * unit),
        5 * unit,
        Paint()..color = StagePalette.ink,
      );
  }

  @override
  bool shouldRepaint(_ExpressionPainter oldDelegate) => false;
}

/// A footswitch box with one or two switches, each named under it
/// (`ext_art.py`, `single` and `dual`).
class SwitchPedalDrawing extends StatelessWidget {
  /// Creates a [SwitchPedalDrawing].
  const new({
    required this.looks,
    required this.labels,
    this.switchSize = 86,
    super.key,
  });

  /// How each switch looks, left to right: one or two.
  final List<SwitchLook> looks;

  /// The words under each switch, or empty for none.
  final List<String> labels;

  /// The diameter of each switch.
  final double switchSize;

  @override
  Widget build(BuildContext context) {
    final gap = switchSize * 0.75;
    final pad = switchSize * 0.33;
    final boxWidth = looks.length * switchSize + (looks.length - 1) * gap;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: EdgeInsets.symmetric(horizontal: pad * 1.4, vertical: pad),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(switchSize * 0.24),
            border: Border.all(color: StagePalette.ink, width: 3),
          ),
          child: SizedBox(
            width: boxWidth,
            height: switchSize,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (final (index, look) in looks.indexed)
                  _Footswitch(
                    key: Key('switch_drawing_$index'),
                    look: look,
                    size: switchSize,
                  ),
              ],
            ),
          ),
        ),
        if (labels.isNotEmpty) ...[
          const SizedBox(height: 10),
          // Each name centred under its switch, free to be wider than it.
          SizedBox(
            width: boxWidth,
            height: switchSize * 0.3,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                for (final (index, label) in labels.indexed)
                  Positioned(
                    left: index * (switchSize + gap) - gap / 2,
                    width: switchSize + gap,
                    top: 0,
                    child: BoardText(
                      label,
                      size: switchSize * 0.2,
                      weight: FontWeight.w800,
                      spacing: 1.2,
                      align: TextAlign.center,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _Footswitch extends StatelessWidget {
  const new({required this.look, required this.size, super.key});

  final SwitchLook look;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(painter: _FootswitchPainter(look)),
  );
}

class _FootswitchPainter extends CustomPainter {
  const new(this.look);

  final SwitchLook look;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    final outer = size.width / 2 * 0.82;
    final ink = Paint()
      ..color = StagePalette.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    if (look == SwitchLook.pressed) {
      canvas
        ..drawCircle(centre, outer, Paint()..color = StagePalette.ink)
        ..drawCircle(
          centre,
          outer * 0.72,
          Paint()
            ..color = StagePalette.block
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      return;
    }
    canvas
      ..drawCircle(centre, outer, ink)
      ..drawCircle(
        centre,
        outer * 0.68,
        Paint()
          ..color = PedalBoardPalette.stroke
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    if (look == SwitchLook.marked) {
      final ring = size.width / 2 - 1.5;
      const dashes = 28;
      final dash = Paint()
        ..color = StagePalette.ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round;
      for (var i = 0; i < dashes; i++) {
        final start = i * 2 * math.pi / dashes;
        canvas.drawArc(
          Rect.fromCircle(center: centre, radius: ring),
          start,
          math.pi / dashes * 0.9,
          false,
          dash,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_FootswitchPainter oldDelegate) =>
      oldDelegate.look != look;
}
