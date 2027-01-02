import 'package:flutter/widgets.dart';

/// The glyphs the Library boards draw (SEG-235), transcribed from their
/// 24-unit SVG paths with round caps and joins. The close cross is
/// `StageGlyph.close`.
enum LibraryGlyph {
  /// Search: a circle of radius 6 at (11, 11) and `M16 16l4 4`.
  search,

  /// Back: `M15 5l-7 7 7 7`.
  back,

  /// The chosen start's tick: `M5 12l5 5 9-10`.
  tick,

  /// A choice that cannot be used: `M12 4 2.5 20h19zM12 10v4M12 17v.5`.
  warning,
}

/// Draws a [LibraryGlyph] scaled to its box, with the board's stroke.
class LibraryGlyphPainter extends CustomPainter {
  /// Creates a [LibraryGlyphPainter].
  const new({required this.glyph, required this.color, required this.stroke});

  /// Which glyph.
  final LibraryGlyph glyph;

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
    switch (glyph) {
      case LibraryGlyph.search:
        canvas
          ..drawCircle(const Offset(11, 11), 6, paint)
          ..drawLine(const Offset(16, 16), const Offset(20, 20), paint);
      case LibraryGlyph.back:
        canvas.drawPath(
          Path()
            ..moveTo(15, 5)
            ..lineTo(8, 12)
            ..lineTo(15, 19),
          paint,
        );
      case LibraryGlyph.tick:
        canvas.drawPath(
          Path()
            ..moveTo(5, 12)
            ..lineTo(10, 17)
            ..lineTo(19, 7),
          paint,
        );
      case LibraryGlyph.warning:
        canvas.drawPath(
          Path()
            ..moveTo(12, 4)
            ..lineTo(2.5, 20)
            ..lineTo(21.5, 20)
            ..close()
            ..moveTo(12, 10)
            ..lineTo(12, 14)
            ..moveTo(12, 17)
            ..lineTo(12, 17.5),
          paint,
        );
    }
  }

  @override
  bool shouldRepaint(LibraryGlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph ||
      oldDelegate.color != color ||
      oldDelegate.stroke != stroke;
}

/// A [LibraryGlyph] in a [size] square.
class LibraryGlyphView extends StatelessWidget {
  /// Creates a [LibraryGlyphView].
  const new({
    required this.glyph,
    required this.color,
    required this.size,
    required this.stroke,
    super.key,
  });

  /// Which glyph.
  final LibraryGlyph glyph;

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
      painter: LibraryGlyphPainter(glyph: glyph, color: color, stroke: stroke),
    ),
  );
}
