import 'package:material_ui/material_ui.dart';
import 'package:segno/common/svg_path.dart';

/// The line pictures of the Sound page's pedalboard, each in a box of 24.
enum BoardGlyph {
  /// A microphone.
  mic('M5 11a7 7 0 0 0 14 0M12 18v4M8.5 22h7', boxes: [(9, 2, 6, 12, 3)]),

  /// A guitar or a bass.
  guitar(
    'M20.5 3.5L13 11M18.5 2l3.5 3.5M12.8 9.2c-1.5-1.6-4-1.7-5 .1-.5 1-1.2 '
    '1.4-2.2 1.6C2.3 11.5 1.5 15 3.8 18.3l1.9 1.9c3.3 2.3 6.8 1.5 7.4-1.8 '
    '.2-1 .6-1.7 1.6-2.2 1.8-1 1.7-3.5 .1-5z',
    circles: [(8.8, 15.2, 1.9)],
  ),

  /// A piano.
  keys(
    'M8.7 13v6M15.3 13v6M7 5v8h3.4V5M13.6 5v8H17V5',
    boxes: [(2, 5, 20, 14, 2)],
  ),

  /// A synthesizer.
  synth(
    'M5 10h.01M9 10h.01M13 10h5M6 14v5M10 14v5M14 14v5M18 14v5',
    boxes: [(2, 6, 20, 13, 2)],
  ),

  /// Drum pads.
  pads(
    '',
    boxes: [
      (3, 3, 7.5, 7.5, 1.5),
      (13.5, 3, 7.5, 7.5, 1.5),
      (3, 13.5, 7.5, 7.5, 1.5),
      (13.5, 13.5, 7.5, 7.5, 1.5),
    ],
  ),

  /// A drum.
  drum(
    'M3 9a9 4 0 0 0 18 0a9 4 0 0 0 -18 0M3 9v7a9 4 0 0 0 18 0V9M8 5L3 1 '
    'M16 5l5-4',
  ),

  /// A jack nobody has said what is on.
  jack('M12 2v5M9.5 7h5v7h-5zM12 14v3a4 4 0 0 1-4 4H4'),

  /// Everything together.
  mix('M3 12h2l2-6 3 13 3-15 3 12 2-4h3'),

  /// A speaker.
  speaker(
    'M12 6.5h.01',
    boxes: [(5, 2, 14, 20, 2.5)],
    circles: [(12, 14.5, 4)],
  ),

  /// Headphones.
  phones(
    'M4 15v-3a8 8 0 0 1 16 0v3',
    boxes: [(2.5, 14, 5, 7, 2), (16.5, 14, 5, 7, 2)],
  ),

  /// The song file.
  note('M9 18V5l11-2v13', circles: [(6, 18, 3), (17, 16, 3)]),

  /// The metronome.
  click('M8 3h8l3 18H5zM12 16l5-9M6 16h12'),

  /// Back.
  back('M15 5l-7 7 7 7'),

  /// Forward.
  forward('M9 5l7 7-7 7'),

  /// Close.
  close('M6 6l12 12M18 6L6 18'),

  /// Add.
  plus('M12 4v16M4 12h16'),

  /// On or off.
  power('M12 3v9M6.5 6.5a8 8 0 1 0 11 0'),

  /// One for another.
  swap('M4 8h15l-4-4M20 16H5l4 4'),

  /// Remove.
  trash('M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13'),

  /// Copy.
  copy(
    'M16 8V5.5a2.5 2.5 0 0 0-2.5-2.5h-7a2.5 2.5 0 0 0-2.5 2.5v8a2.5 2.5 0 0 0 '
    '2.5 2.5H8',
    boxes: [(8, 8, 12, 13, 2.5)],
  ),

  /// Levels.
  faders('M6 3v18M12 3v18M18 3v18', bars: [(3.5, 15), (9.5, 8), (15.5, 13)]),

  /// Rename.
  pen('M4 20h4L19.5 8.5a2.8 2.8 0 0 0-4-4L4 16z'),

  /// Save.
  save('M12 4v11M7.5 10.5L12 15l4.5-4.5M4 20h16'),

  /// Undo.
  undo('M8 5L4 9l4 4M4 9h10a6 6 0 0 1 0 12h-3'),

  /// Back to how it comes.
  reset('M4 4v5h5M4.6 9A8 8 0 1 1 4 13.5'),

  /// Something is not as asked.
  attention('M12 7v6M12 16.8h.01', circles: [(12, 12, 9.5)]),

  /// Chosen.
  check('M5 12.5l4.5 4.5L19 7.5');

  new(
    this._lines, {
    this._boxes = const [],
    this._circles = const [],
    this._bars = const [],
  });

  final String _lines;
  final List<(double, double, double, double, double)> _boxes;
  final List<(double, double, double)> _circles;

  /// Fader caps: a thick line of 5 from each point.
  final List<(double, double)> _bars;

  static final Map<BoardGlyph, Path> _paths = {};

  /// Its lines, boxes and circles.
  Path get path => _paths.putIfAbsent(this, () {
    final path = svgPath(_lines);
    for (final (x, y, w, h, r) in _boxes) {
      path.addRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(r)),
      );
    }
    for (final (x, y, r) in _circles) {
      path.addOval(Rect.fromCircle(center: Offset(x, y), radius: r));
    }
    return path;
  });
}

/// A [BoardGlyph] of [size] in [color].
class BoardGlyphView extends StatelessWidget {
  /// Creates a [BoardGlyphView].
  const new({
    required this.glyph,
    required this.color,
    this.size = 36,
    super.key,
  });

  /// Which picture.
  final BoardGlyph glyph;

  /// Its lines' colour.
  final Color color;

  /// The side of its box.
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _GlyphPainter(glyph, color),
  );
}

class _GlyphPainter extends CustomPainter {
  const new(this.glyph, this.color);

  final BoardGlyph glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(glyph.path, paint);
    paint.strokeWidth = 3.5;
    for (final (x, y) in glyph._bars) {
      canvas.drawLine(Offset(x, y), Offset(x + 5, y), paint);
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph || oldDelegate.color != color;
}

/// The picture for an input called [name]: what the name says is plugged in,
/// in English or Spanish. [instrument] says it is one of the console's own.
BoardGlyph boardInputGlyph(String name, {bool instrument = false}) {
  final words = name.toLowerCase();
  bool says(List<String> any) => any.any(words.contains);
  // The drums first: a drum mic is a drum.
  if (says(const ['drum kit', 'pads', 'sampler'])) return BoardGlyph.pads;
  if (says(const ['drum', 'kick', 'snare', 'bater', 'bombo', 'cajón'])) {
    return BoardGlyph.drum;
  }
  if (says(const ['guitar', 'bass', 'bajo', 'gtr'])) return BoardGlyph.guitar;
  if (says(const ['synth', 'sinte'])) return BoardGlyph.synth;
  if (says(const ['piano', 'keys', 'keyboard', 'organ', 'teclado', 'órgano'])) {
    return BoardGlyph.keys;
  }
  if (says(const ['mic', 'voc', 'voz', 'voice', 'vox', 'micr'])) {
    return BoardGlyph.mic;
  }
  return instrument ? BoardGlyph.synth : BoardGlyph.jack;
}
