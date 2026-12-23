import 'dart:ui';

/// Reads the path data of an SVG `d` attribute into a [Path], so a glyph
/// the redesign boards draw can be copied from the board as written.
///
/// Covers the commands the boards use: `M`, `L`, `H`, `V`, `C`, `A` and `Z`, in
/// absolute and relative forms. Anything else is a programming error.
Path svgPath(String d) {
  final tokens = RegExp(r'[MmLlHhVvCcAaZz]|-?(?:\d+\.?\d*|\.\d+)(?:e-?\d+)?')
      .allMatches(d)
      .map((m) => m.group(0)!)
      .toList();
  final path = Path();
  var i = 0;
  var command = '';
  var x = 0.0;
  var y = 0.0;
  var startX = 0.0;
  var startY = 0.0;
  double next() => double.parse(tokens[i++]);
  bool isCommand(String token) => RegExp('[A-Za-z]').hasMatch(token);
  while (i < tokens.length) {
    if (isCommand(tokens[i])) command = tokens[i++];
    final relative = command == command.toLowerCase();
    final ox = relative ? x : 0.0;
    final oy = relative ? y : 0.0;
    switch (command.toUpperCase()) {
      case 'M':
        x = ox + next();
        y = oy + next();
        path.moveTo(x, y);
        startX = x;
        startY = y;
        // Pairs after a move are lines, as SVG reads them.
        command = relative ? 'l' : 'L';
      case 'L':
        x = ox + next();
        y = oy + next();
        path.lineTo(x, y);
      case 'H':
        x = ox + next();
        path.lineTo(x, y);
      case 'V':
        y = oy + next();
        path.lineTo(x, y);
      case 'C':
        final x1 = ox + next();
        final y1 = oy + next();
        final x2 = ox + next();
        final y2 = oy + next();
        x = ox + next();
        y = oy + next();
        path.cubicTo(x1, y1, x2, y2, x, y);
      case 'A':
        final rx = next();
        final ry = next();
        final rotation = next();
        final large = next() != 0;
        final sweep = next() != 0;
        x = ox + next();
        y = oy + next();
        path.arcToPoint(
          Offset(x, y),
          radius: Radius.elliptical(rx, ry),
          rotation: rotation,
          largeArc: large,
          clockwise: sweep,
        );
      case 'Z':
        path.close();
        x = startX;
        y = startY;
      default:
        throw ArgumentError.value(d, 'd', 'unsupported command $command');
    }
  }
  return path;
}
