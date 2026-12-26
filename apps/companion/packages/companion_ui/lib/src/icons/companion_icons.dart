import 'dart:ui';

import 'package:companion_ui/src/icons/svg_path.dart';

/// A line or a shape of an icon.
sealed class const _Part({
  /// Whether it is filled as well as drawn.
  final bool filled = false,
}) {
  Path get path;
}

class const _Line(final String d, {super.filled}) extends _Part {
  @override
  Path get path => svgPath(d);
}

class const _Round(
  final double x,
  final double y,
  final double r, {
  super.filled,
}) extends _Part {
  @override
  Path get path =>
      Path()..addOval(Rect.fromCircle(center: Offset(x, y), radius: r));
}

class const _Oval(
  final double x,
  final double y,
  final double rx,
  final double ry,
) extends _Part {
  @override
  Path get path => Path()
    ..addOval(
      Rect.fromCenter(center: Offset(x, y), width: rx * 2, height: ry * 2),
    );
}

class const _Box(
  final double x,
  final double y,
  final double width,
  final double height,
  final double r, {
  super.filled,
}) extends _Part {
  @override
  Path get path => Path()
    ..addRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(x, y, width, height),
        Radius.circular(r),
      ),
    );
}

/// The icons of the design, drawn as lines on a grid of 24. The drums are on
/// one of 48.
enum CompanionIcons {
  /// The tab of the levels.
  mix([
    _Line('M6 4v16M12 4v16M18 4v16'),
    _Round(6, 9, 2.4, filled: true),
    _Round(12, 15, 2.4, filled: true),
    _Round(18, 7, 2.4, filled: true),
  ]),

  /// The tab of the pedals.
  sounds([
    _Box(5, 3, 14, 18, 2.5),
    _Round(9.5, 8, 1.5, filled: true),
    _Round(14.5, 8, 1.5, filled: true),
    _Round(12, 16, 2.2),
  ]),

  /// The tab of the pads.
  beat([
    _Box(3.5, 3.5, 7, 7, 1.8),
    _Box(13.5, 3.5, 7, 7, 1.8, filled: true),
    _Box(3.5, 13.5, 7, 7, 1.8, filled: true),
    _Box(13.5, 13.5, 7, 7, 1.8),
  ]),

  /// The tab of the words.
  words([_Line('M4 5h16v11H4zM12 16v4M8 20h8M7.500 9h9M7.500 12h5')]),

  /// The tab of the songs.
  songs([_Line('M9 18V5l11-2v13'), _Round(6, 18, 3), _Round(17, 16, 3)]),

  /// The tab of the takes.
  takes([_Round(12, 12, 9), _Round(12, 12, 3.5, filled: true)]),

  /// Starts the music.
  play([_Line('M7 5l11 7-11 7z', filled: true)]),

  /// Stops the music.
  stop([_Box(6, 6, 12, 12, 1.5, filled: true)]),

  /// To the one before.
  back([_Line('M15 5l-7 7 7 7')]),

  /// To the next one.
  next([_Line('m9 5 7 7-7 7')]),

  /// Closes what is open.
  close([_Line('M6 6l12 12M18 6 6 18')]),

  /// Adds one.
  add([_Line('M12 5v14M5 12h14')]),

  /// Takes the last change back.
  undo([_Line('M8 5 4 9l4 4M4 9h10a6 6 0 0 1 0 12h-3')]),

  /// Makes the change again.
  redo([_Line('M16 5 20 9l-4 4M20 9h-10a6 6 0 0 0 0 12h3')]),

  /// What a finger moves a row by.
  grip([_Line('M5 9h14M5 15h14')]),

  /// A take to keep.
  star([_Line(_star)]),

  /// A take that is kept.
  starred([_Line(_star, filled: true)]),

  /// Sends a file out of the app.
  send([_Line('M12 15V4M8 8l4-4 4 4M5 13v6h14v-6')]),

  /// Gets a take from the console.
  download([_Line('M12 4v11M8 11l4 4 4-4M5 19h14')]),

  /// Opens a take in the editor.
  edit([_Line('M4 7h16M4 12h7M4 17h16M15 9.500v5M12.500 12h5')]),

  /// Removes it.
  remove([_Line('M5 7h14M10 7V4h4v3M7 7l1 13h8l1-13')]),

  /// Repeats what is picked.
  repeat([
    _Line(
      'M4 12a7 7 0 0 1 12-5l3 3M20 12a7 7 0 0 1-12 5l-3-3M19 5v5h-5M5 19v-5h5',
    ),
  ]),

  /// Done.
  done([_Line('M5 12l5 5 9-10')]),

  /// Switches off.
  power([_Line('M12 3v9M6.500 7a8 8 0 1 0 11 0')]),

  /// Something the console does not let the app change now. The drawing has no
  /// such icon.
  locked([_Box(5, 11, 14, 9, 2), _Line('M8 11V8a4 4 0 0 1 8 0v3')]),

  /// An input with a voice.
  microphone([
    _Box(9, 2, 6, 12, 3),
    _Line('M5 11a7 7 0 0 0 14 0M12 18v4M8.5 22h7'),
  ]),

  /// An input with a guitar.
  guitar([
    _Line(
      'M20.5 3.5 13 11M18.5 2l3.5 3.5M12.8 9.2c-1.5-1.6-4-1.7-5 .1-.5 1-1.200 '
      '1.400-2.200 1.600C2.300 11.500 1.500 15 3.800 18.300l1.900 1.900c3.300 '
      '2.300 6.800 1.500 7.400-1.800.2-1 .6-1.700 1.600-2.200 1.800-1 '
      '1.700-3.500.1-5z',
    ),
    _Round(8.8, 15.2, 1.9),
  ]),

  /// An input with a keyboard.
  keyboard([
    _Box(2, 5, 20, 14, 2),
    _Line('M8.700 5v14M15.300 5v14M7 5v8h3.400V5M13.600 5v8H17V5'),
  ]),

  /// The loop of a track.
  loop([_Line('M3 12h2l2-6 3 13 3-15 3 12 2-4h3')]),

  /// A drum pad.
  kick([
    _Round(24, 22, 15),
    _Round(24, 22, 6),
    _Line('M13 33 8 42M35 33l5 9M24 28v14'),
  ], grid: 48),

  /// A drum pad.
  snare([
    _Oval(24, 15, 17, 6),
    _Line(
      'M7 15v14c0 3.300 7.600 6 17 6s17-2.700 17-6V15M12 20.500v12M20 '
      '21.500v13M28 21.500v13M36 20.500v12',
    ),
  ], grid: 48),

  /// A drum pad.
  hats([
    _Line(
      'M5 20c8-1 12-4 19-4s11 3 19 4c-8 1-12 1.500-19 1.500S13 21 5 20zM5 '
      '24c8 1 12 4 19 4s11-3 19-4M24 8v8M24 28v14',
    ),
  ], grid: 48),

  /// A drum pad.
  openHat([
    _Line(
      'M5 15c8-1 12-4 19-4s11 3 19 4c-8 1-12 1.500-19 1.500S13 16 5 15zM5 '
      '27c8 1 12 4 19 4s11-3 19-4c-8-1-12-1.500-19-1.500S13 26 5 27zM24 '
      '5v6M24 16.500v9M24 31v12',
    ),
  ], grid: 48),

  /// A drum pad.
  crash([
    _Line(
      'M5 25C12 17 32 8 43 9c-3 9-22 19-38 16zM24 17l1.500 4M26 23v20M18 '
      '43h16M22 15.500l5-2',
    ),
  ], grid: 48),

  /// A drum pad.
  clap([
    _Line(
      'M14 40c-5-6-6-11-3-17l5-9c1.500-2.500 5-.800 4 2l-2 5 11-9c2.500-2 '
      '5 1 3 3l3-1c2.600-.800 4 2 2 4l1 1c2 1 1.500 3 0 4L27 38c-3 3-9 4-13 '
      '2zM30 5v4M37 6l-2 4M43 11l-4 2',
    ),
  ], grid: 48),

  /// A drum pad.
  rim([
    _Oval(24, 24, 17, 6),
    _Line('M7 24v10c0 3.300 7.600 6 17 6s17-2.700 17-6V24M6 12l34 11'),
  ], grid: 48),

  /// A drum pad.
  snap([
    _Line(
      'M18 42V30l-5-6c-2-3 1-5 3-3l5 4 8-15c1.500-2.500 5-1 4 2l-5 12 '
      '6-3c3-1 4 2 2 4l-6 9v8M8 12l3 3M15 6l1 4M6 20h4',
    ),
  ], grid: 48),

  /// A drum pad.
  tambourine([
    _Round(24, 24, 16),
    _Round(24, 24, 10),
    _Line(
      'M24 6v4M24 38v4M6 24h4M38 24h4M11 11l3 3M34 34l3 3M37 11l-3 3M14 '
      '34l-3 3',
    ),
  ], grid: 48);

  new(this._parts, {this.grid = 24});

  static const _star =
      'm12 3.500 2.600 5.500 6 .800-4.400 4.200 1.100 6-5.300-2.900L6.700 '
      '20l1.100-6-4.400-4.200 6-.800z';

  final List<_Part> _parts;

  /// The side of the square the icon is drawn on.
  final double grid;

  static final Map<CompanionIcons, List<(Path, bool)>> _paths = {};

  /// Draws the icon in [color] into a square of [size], with lines [stroke]
  /// wide on the [grid].
  void paint(
    Canvas canvas,
    double size, {
    required Color color,
    required double stroke,
  }) {
    final paths = _paths[this] ??= [
      for (final part in _parts) (part.path, part.filled),
    ];
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas
      ..save()
      ..scale(size / grid);
    for (final (path, filled) in paths) {
      if (filled) canvas.drawPath(path, Paint()..color = color);
      canvas.drawPath(path, line);
    }
    canvas.restore();
  }
}
