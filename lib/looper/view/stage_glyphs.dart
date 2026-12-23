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

  /// Undo, a notice's offer to put a change back: `M9 14 4 9l5-5` and
  /// `M4 9h10.5a5.5 5.5 0 0 1 0 11H11`.
  undo,

  /// A warning's triangle with its mark: `m21.73 18-8-14a2 2 0 0 0-3.48 0l-8
  /// 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3`, `M12 9v4`, `M12 17h.01`.
  warn,

  /// A confirmation's check in a circle of radius 10: `m9 12 2 2 4-4`.
  check,

  /// A plug with a spark, for power.
  plug,

  /// An expression pedal: a 14x18 body at (5, 3), radius 3, and `M9 8h6`.
  pedal,

  /// A USB drive's mark: `M12 3v14`, `M8 7l4-4 4 4`, a head of radius 2 at
  /// (12, 19), and `M12 13l-4-2v-2M12 11l4-2V7`.
  usb,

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

  /// A tick, `M5 12l5 5 9-10` (SEG-233, `Sound`).
  tick,

  /// A speaker with a cross, `M4 9v6h4l5 4V5L8 9z` and `M16 9l5 6M21 9l-5 6`
  /// (SEG-233, `Sound`'s Mute).
  speakerOff,

  /// Back, `M15 5l-7 7 7 7` (SEG-233, `FxPedals`).
  back,

  /// More, `M9 6l6 6-6 6` (SEG-233, `FxPedals`).
  chevron,
}

/// Draws a [StageGlyph] scaled to its box, with the board's stroke.
class StageGlyphPainter extends CustomPainter {
  /// Creates a [StageGlyphPainter].
  const new({
    required this.glyph,
    required this.color,
    required this.stroke,
    required this.stagePalette,
  });

  final StagePalette stagePalette;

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
      case StageGlyph.undo:
        canvas
          ..drawPath(
            Path()
              ..moveTo(9, 14)
              ..lineTo(4, 9)
              ..lineTo(9, 4),
            paint,
          )
          ..drawPath(
            Path()
              ..moveTo(4, 9)
              ..lineTo(14.5, 9)
              ..arcToPoint(
                const Offset(14.5, 20),
                radius: const Radius.circular(5.5),
              )
              ..lineTo(11, 20),
            paint,
          );
      case StageGlyph.warn:
        canvas.drawPath(
          Path()
            ..moveTo(21.73, 18)
            ..lineTo(13.73, 4)
            ..arcToPoint(
              const Offset(10.25, 4),
              radius: const Radius.circular(2),
              clockwise: false,
            )
            ..lineTo(2.25, 18)
            ..arcToPoint(
              const Offset(4, 21),
              radius: const Radius.circular(2),
              clockwise: false,
            )
            ..lineTo(20, 21)
            ..arcToPoint(
              const Offset(21.73, 18),
              radius: const Radius.circular(2),
              clockwise: false,
            ),
          paint,
        );
        line(12, 9, 12, 13);
        line(12, 17, 12.01, 17);
      case StageGlyph.check:
        canvas
          ..drawCircle(const Offset(12, 12), 10, paint)
          ..drawPath(
            Path()
              ..moveTo(9, 12)
              ..lineTo(11, 14)
              ..lineTo(15, 10),
            paint,
          );
      case StageGlyph.plug:
        canvas
          ..drawPath(
            Path()
              ..moveTo(6.3, 20.3)
              ..arcToPoint(
                const Offset(9.7, 20.3),
                radius: const Radius.circular(2.4),
                clockwise: false,
              )
              ..lineTo(12, 18)
              ..lineTo(6, 12)
              ..lineTo(3.7, 14.3)
              ..arcToPoint(
                const Offset(3.7, 17.7),
                radius: const Radius.circular(2.4),
                clockwise: false,
              )
              ..close(),
            paint,
          )
          ..drawPath(
            Path()
              ..moveTo(18, 3)
              ..lineTo(14, 7)
              ..lineTo(20, 7)
              ..lineTo(16, 11),
            paint,
          );
        line(2, 22, 5, 19);
        line(7.5, 13.5, 10, 11);
        line(10.5, 16.5, 13, 14);
      case StageGlyph.pedal:
        canvas.drawRRect(
          RRect.fromLTRBR(5, 3, 19, 21, const Radius.circular(3)),
          paint,
        );
        line(9, 8, 15, 8);
      case StageGlyph.usb:
        line(12, 3, 12, 17);
        canvas
          ..drawPath(
            Path()
              ..moveTo(8, 7)
              ..lineTo(12, 3)
              ..lineTo(16, 7),
            paint,
          )
          ..drawCircle(const Offset(12, 19), 2, paint)
          ..drawPath(
            Path()
              ..moveTo(12, 13)
              ..lineTo(8, 11)
              ..lineTo(8, 9),
            paint,
          )
          ..drawPath(
            Path()
              ..moveTo(12, 11)
              ..lineTo(16, 9)
              ..lineTo(16, 7),
            paint,
          );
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
        final knob = Paint()..color = stagePalette.sheet;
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
      case StageGlyph.tick:
        canvas.drawPath(
          Path()
            ..moveTo(5, 12)
            ..lineTo(10, 17)
            ..lineTo(19, 7),
          paint,
        );
      case StageGlyph.speakerOff:
        canvas.drawPath(
          Path()
            ..moveTo(4, 9)
            ..lineTo(4, 15)
            ..lineTo(8, 15)
            ..lineTo(13, 19)
            ..lineTo(13, 5)
            ..lineTo(8, 9)
            ..close(),
          paint,
        );
        line(16, 9, 21, 15);
        line(21, 9, 16, 15);
      case StageGlyph.back:
        canvas.drawPath(
          Path()
            ..moveTo(15, 5)
            ..lineTo(8, 12)
            ..lineTo(15, 19),
          paint,
        );
      case StageGlyph.chevron:
        canvas.drawPath(
          Path()
            ..moveTo(9, 6)
            ..lineTo(15, 12)
            ..lineTo(9, 18),
          paint,
        );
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
      oldDelegate.stroke != stroke ||
      oldDelegate.stagePalette != stagePalette;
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
      painter: StageGlyphPainter(
        glyph: glyph,
        color: color,
        stroke: stroke,
        stagePalette: context.stagePalette,
      ),
    ),
  );
}
