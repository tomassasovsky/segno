import 'package:flutter/widgets.dart';
import 'package:segno/theme/theme.dart';

/// The glyphs the redesign boards draw on the band and in the stage menu
/// (SEG-228), transcribed from the boards' own 24-unit SVG paths with round
/// caps and joins, rather than taken from an icon font.
enum StageGlyph {
  /// Three lines: `M4 7h16M4 12h16M4 17h16`.
  menu,

  /// The close cross: `M6 6l12 12M18 6L6 18`.
  close,

  /// The padlock: a 14x10 body at (5, 11), radius 2, and its shackle
  /// `M8 11V8a4 4 0 0 1 8 0v3`.
  lock,

  /// Sessions: a pair of notes, `M9 18V5l11-2v13` with heads of radius 3 at
  /// (6, 18) and (17, 16).
  sessions,

  /// Sound: three faders at x 6, 12 and 18 with knobs at heights 9, 15
  /// and 7, filled with the sheet colour.
  sound,

  /// Instruments: a keyboard, an 18x14 body at (3, 5) with keys at x 8, 12
  /// and 16.
  instruments,

  /// Setup: two sliders, `M4 7h10M18 7h2M4 17h4M12 17h8` with knobs at
  /// (16, 7) and (10, 17).
  setup,
}

/// Draws a [StageGlyph] scaled to its box, with the board's stroke.
class StageGlyphPainter extends CustomPainter {
  /// Creates a [StageGlyphPainter].
  const new({required this.glyph, required this.color, required this.stroke});

  /// Which glyph.
  final StageGlyph glyph;

  /// The stroke colour.
  final Color color;

  /// The stroke width in the 24-unit box.
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    void line(double x1, double y1, double x2, double y2) =>
        canvas.drawLine(Offset(x1, y1), Offset(x2, y2), paint);
    switch (glyph) {
      case StageGlyph.menu:
        line(4, 7, 20, 7);
        line(4, 12, 20, 12);
        line(4, 17, 20, 17);
      case StageGlyph.close:
        line(6, 6, 18, 18);
        line(18, 6, 6, 18);
      case StageGlyph.lock:
        canvas
          ..drawRRect(
            RRect.fromLTRBR(5, 11, 19, 21, const Radius.circular(2)),
            paint,
          )
          ..drawPath(
            Path()
              ..moveTo(8, 11)
              ..lineTo(8, 8)
              ..arcToPoint(
                const Offset(16, 8),
                radius: const Radius.circular(4),
              )
              ..lineTo(16, 11),
            paint,
          );
      case StageGlyph.sessions:
        canvas
          ..drawPath(
            Path()
              ..moveTo(9, 18)
              ..lineTo(9, 5)
              ..lineTo(20, 3)
              ..lineTo(20, 16),
            paint,
          )
          ..drawCircle(const Offset(6, 18), 3, paint)
          ..drawCircle(const Offset(17, 16), 3, paint);
      case StageGlyph.sound:
        line(6, 4, 6, 20);
        line(12, 4, 12, 20);
        line(18, 4, 18, 20);
        final knob = Paint()..color = StagePalette.sheet;
        for (final centre in const [
          Offset(6, 9),
          Offset(12, 15),
          Offset(18, 7),
        ]) {
          canvas
            ..drawCircle(centre, 2.2, knob)
            ..drawCircle(centre, 2.2, paint);
        }
      case StageGlyph.instruments:
        canvas.drawRRect(
          RRect.fromLTRBR(3, 5, 21, 19, const Radius.circular(2)),
          paint,
        );
        for (final x in const [8.0, 12.0, 16.0]) {
          line(x, 5, x, 13);
          line(x, 13, x, 19);
        }
      case StageGlyph.setup:
        line(4, 7, 14, 7);
        line(18, 7, 20, 7);
        line(4, 17, 8, 17);
        line(12, 17, 20, 17);
        canvas
          ..drawCircle(const Offset(16, 7), 2, paint)
          ..drawCircle(const Offset(10, 17), 2, paint);
    }
  }

  @override
  bool shouldRepaint(StageGlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph ||
      oldDelegate.color != color ||
      oldDelegate.stroke != stroke;
}

/// A [StageGlyph] in a [size] square.
class StageGlyphView extends StatelessWidget {
  /// Creates a [StageGlyphView].
  const new({
    required this.glyph,
    required this.color,
    this.size = 28,
    this.stroke = 2,
    super.key,
  });

  /// Which glyph.
  final StageGlyph glyph;

  /// The stroke colour.
  final Color color;

  /// The box's side.
  final double size;

  /// The stroke width in the 24-unit box.
  final double stroke;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(
      painter: StageGlyphPainter(glyph: glyph, color: color, stroke: stroke),
    ),
  );
}
