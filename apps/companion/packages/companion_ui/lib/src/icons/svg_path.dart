import 'dart:ui';

/// Reads the path data of an SVG `d` attribute, so an icon is copied from the
/// drawing as it is written there.
///
/// It knows the commands the drawing uses: `M`, `L`, `H`, `V`, `C`, `S`, `A`
/// and `Z`, absolute and relative. Another one is a mistake in the code.
Path svgPath(String d) {
  final tokens = RegExp(r'[A-Za-z]|-?(?:\d+\.?\d*|\.\d+)')
      .allMatches(d)
      .map((match) => match.group(0)!)
      .toList();
  final path = Path();
  var next = 0;
  var command = '';
  var at = Offset.zero;
  var start = Offset.zero;
  // Where the last curve came from, for an `S`, which goes on from it.
  Offset? control;
  double number() => double.parse(tokens[next++]);
  Offset point(Offset from) => from + Offset(number(), number());
  while (next < tokens.length) {
    if (RegExp('[A-Za-z]').hasMatch(tokens[next])) command = tokens[next++];
    final relative = command == command.toLowerCase();
    final from = relative ? at : Offset.zero;
    Offset? curved;
    switch (command.toUpperCase()) {
      case 'M':
        start = at = point(from);
        path.moveTo(at.dx, at.dy);
        // Pairs after a move are lines.
        command = relative ? 'l' : 'L';
      case 'L':
        at = point(from);
        path.lineTo(at.dx, at.dy);
      case 'H':
        at = Offset(from.dx + number(), at.dy);
        path.lineTo(at.dx, at.dy);
      case 'V':
        at = Offset(at.dx, from.dy + number());
        path.lineTo(at.dx, at.dy);
      case 'C' || 'S':
        final first = command.toUpperCase() == 'C'
            ? point(from)
            : at * 2 - (control ?? at);
        curved = point(from);
        at = point(from);
        path.cubicTo(first.dx, first.dy, curved.dx, curved.dy, at.dx, at.dy);
      case 'A':
        final radius = Radius.elliptical(number(), number());
        final rotation = number();
        final large = number() != 0;
        final sweep = number() != 0;
        at = point(from);
        path.arcToPoint(
          at,
          radius: radius,
          rotation: rotation,
          largeArc: large,
          clockwise: sweep,
        );
      case 'Z':
        path.close();
        at = start;
      default:
        throw ArgumentError.value(d, 'd', 'has an unknown command $command');
    }
    control = curved;
  }
  return path;
}
