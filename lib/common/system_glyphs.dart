import 'package:flutter/widgets.dart';

/// The line glyphs the System screens and Audio interface boards draw
/// (SEG-236), transcribed from the boards' 24-unit SVG paths with round caps
/// and joins rather than taken from an icon font.
enum SystemGlyph {
  /// `M5 12l5 5 9-10`.
  check,

  /// `M12 3v9` and the open circle `M6.3 6.3a8 8 0 1 0 11.4 0`.
  power,

  /// The USB trident: `M12 3v14`, `M8 7l4-4 4 4`, a ring of radius 2 at
  /// (12, 19) and the arms `M12 13l-4-2v-2M12 11l4-2V7`.
  usb,

  /// `M5 12h14M13 6l6 6-6 6`.
  arrow,

  /// The page header's back chevron, `M15 5l-7 7 7 7`.
  back,

  /// A link row's chevron, `M9 5l7 7-7 7`.
  chevron,
}

/// Draws [glyph] scaled to its box, with the board's stroke.
class SystemGlyphPainter extends CustomPainter {
  /// Creates a [SystemGlyphPainter].
  const new({required this.glyph, required this.color, required this.stroke});

  /// Which glyph.
  final SystemGlyph glyph;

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
    Path poly(List<Offset> points) {
      final path = Path()..moveTo(points.first.dx, points.first.dy);
      for (final point in points.skip(1)) {
        path.lineTo(point.dx, point.dy);
      }
      return path;
    }

    switch (glyph) {
      case SystemGlyph.check:
        canvas.drawPath(
          poly(const [Offset(5, 12), Offset(10, 17), Offset(19, 7)]),
          paint,
        );
      case SystemGlyph.power:
        canvas
          ..drawLine(const Offset(12, 3), const Offset(12, 12), paint)
          ..drawPath(
            Path()
              ..moveTo(6.3, 6.3)
              ..arcToPoint(
                const Offset(17.7, 6.3),
                radius: const Radius.circular(8),
                largeArc: true,
                clockwise: false,
              ),
            paint,
          );
      case SystemGlyph.usb:
        canvas
          ..drawLine(const Offset(12, 3), const Offset(12, 17), paint)
          ..drawPath(
            poly(const [Offset(8, 7), Offset(12, 3), Offset(16, 7)]),
            paint,
          )
          ..drawCircle(const Offset(12, 19), 2, paint)
          ..drawPath(
            poly(const [Offset(12, 13), Offset(8, 11), Offset(8, 9)]),
            paint,
          )
          ..drawPath(
            poly(const [Offset(12, 11), Offset(16, 9), Offset(16, 7)]),
            paint,
          );
      case SystemGlyph.arrow:
        canvas
          ..drawLine(const Offset(5, 12), const Offset(19, 12), paint)
          ..drawPath(
            poly(const [Offset(13, 6), Offset(19, 12), Offset(13, 18)]),
            paint,
          );
      case SystemGlyph.back:
        canvas.drawPath(
          poly(const [Offset(15, 5), Offset(8, 12), Offset(15, 19)]),
          paint,
        );
      case SystemGlyph.chevron:
        canvas.drawPath(
          poly(const [Offset(9, 5), Offset(16, 12), Offset(9, 19)]),
          paint,
        );
    }
  }

  @override
  bool shouldRepaint(SystemGlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph ||
      oldDelegate.color != color ||
      oldDelegate.stroke != stroke;
}

/// A [SystemGlyph] in a [size] square.
class SystemGlyphIcon extends StatelessWidget {
  /// Creates a [SystemGlyphIcon].
  const new(
    this.glyph, {
    required this.size,
    required this.color,
    this.stroke = 2,
    super.key,
  });

  /// Which glyph.
  final SystemGlyph glyph;

  /// The square's side.
  final double size;

  /// The stroke colour.
  final Color color;

  /// The stroke width in the 24-unit box.
  final double stroke;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(
      painter: SystemGlyphPainter(glyph: glyph, color: color, stroke: stroke),
    ),
  );
}
