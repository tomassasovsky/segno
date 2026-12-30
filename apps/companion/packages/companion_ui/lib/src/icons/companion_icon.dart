import 'package:companion_ui/src/icons/companion_icons.dart';
import 'package:flutter/widgets.dart';

/// An icon of the design. It says nothing to a screen reader: what it is on
/// does.
class CompanionIcon extends StatelessWidget {
  /// Creates a [CompanionIcon].
  const new(this.icon, {this.size, this.color, this.stroke = 2, super.key});

  /// Which one.
  final CompanionIcons icon;

  /// Its side, 24 when null.
  final double? size;

  /// Its colour. That of the text around it when null.
  final Color? color;

  /// How wide its lines are, on the icon's own grid.
  final double stroke;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size ?? 24),
    painter: _IconPainter(
      icon,
      color ?? DefaultTextStyle.of(context).style.color!,
      stroke,
    ),
  );
}

class const _IconPainter(
  final CompanionIcons icon,
  final Color color,
  final double stroke,
) extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) =>
      icon.paint(canvas, size.shortestSide, color: color, stroke: stroke);

  @override
  bool shouldRepaint(_IconPainter oldDelegate) =>
      icon != oldDelegate.icon ||
      color != oldDelegate.color ||
      stroke != oldDelegate.stroke;
}
