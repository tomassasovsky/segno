import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/theme.dart';

/// The controller drawn over the Learn row (the ExternalMidiLearn board):
/// four knobs, the second one lit, over eight pads, on a soft pool of light.
class MidiControllerDrawing extends StatelessWidget {
  /// Creates a [MidiControllerDrawing].
  const new({super.key});

  /// The well's height.
  static const double height = 270;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(
        painter: _ControllerPainter(setupPalette: context.setupPalette),
      ),
    ),
  );
}

class _ControllerPainter extends CustomPainter {
  const new({required this.setupPalette});

  final SetupPalette setupPalette;

  /// The board's drawing box.
  static const Size _box = Size(520, 230);

  @override
  void paint(Canvas canvas, Size size) {
    _paintWell(canvas, size);
    canvas
      ..save()
      ..translate(
        (size.width - _box.width) / 2,
        (size.height - _box.height) / 2,
      );
    Paint line(Color color, double width) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round;
    final quiet = line(setupPalette.outline, 3);
    final quietHand = line(setupPalette.muted, 4);
    final lit = line(setupPalette.ink, 3);
    final litHand = line(setupPalette.ink, 4);

    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(5, 14, 510, 190),
        const Radius.circular(20),
      ),
      lit,
    );
    for (final (centre, hand) in const [
      (Offset(80, 70), Offset(73.8, 46.8)),
      (Offset(320, 70), Offset(337, 53)),
      (Offset(440, 70), Offset(463.2, 63.8)),
    ]) {
      canvas
        ..drawCircle(centre, 30, quiet)
        ..drawLine(centre, hand, quietHand);
    }
    const knob = Offset(200, 70);
    canvas
      ..drawPath(
        Path()
          ..moveTo(162, 96)
          ..arcToPoint(
            const Offset(238, 96),
            radius: const Radius.circular(46),
            largeArc: true,
          ),
        litHand,
      )
      ..drawCircle(knob, 30, Paint()..color = setupPalette.artFaint)
      ..drawCircle(knob, 30, lit)
      ..drawLine(knob, const Offset(221.8, 59.9), litHand);
    for (var pad = 0; pad < 8; pad++) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(29 + 60.0 * pad, 140, 42, 42),
          const Radius.circular(8),
        ),
        quiet,
      );
    }
    canvas.restore();
  }

  /// `radial-gradient(ellipse at 50% 60%, chosen, block 70%)`, radius 16.
  void _paintWell(Canvas canvas, Size size) {
    const root2 = 1.4142135623730951;
    canvas
      ..save()
      ..clipRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(16)),
      )
      ..translate(size.width / 2, size.height * 0.6)
      ..scale(size.width / 2 * root2, size.height * 0.6 * root2)
      ..drawRect(
        const Rect.fromLTRB(-1, -1, 1, 1),
        Paint()
          ..shader = RadialGradient(
            colors: [setupPalette.optionChosen, setupPalette.block],
            stops: const [0, 0.7],
          ).createShader(const Rect.fromLTRB(-1, -1, 1, 1)),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_ControllerPainter oldDelegate) =>
      oldDelegate.setupPalette != setupPalette;
}
