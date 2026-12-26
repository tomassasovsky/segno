import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// A white grip just outside of an end of what is kept of a take. It lies over
/// the picture and the [inset] on both sides of it, where the grips are when
/// all of the take is kept.
class const TrimEnd({
  /// Where it is over the picture, 0 to 1.
  required final double value,
  required final bool isStart,
  required final double inset,
  required final String label,
  required final String Function(double value) textAt,
  required final ValueChanged<double> onChanged,
  required final VoidCallback onEnd,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      // The drag is wider than the picture, so its ends are beside it.
      final side = inset / constraints.maxWidth;
      final share = 1 - 2 * side;
      double placeOf(double value) => ((value - side) / share).clamp(0, 1);
      return ClipRect(
        // Only the grip can be touched.
        clipper: _GripClipper(
          x: (side + value * share) * constraints.maxWidth,
          isStart: isStart,
        ),
        child: CompanionDrag(
          axis: Axis.horizontal,
          value: side + value * share,
          label: label,
          text: textAt(value),
          textAt: (value) => textAt(placeOf(value)),
          onChanged: (value) => onChanged(placeOf(value)),
          onEnd: onEnd,
          builder: (context, {required held}) => _Grip(
            x: (side + value * share) * constraints.maxWidth,
            isStart: isStart,
            isHeld: held,
          ),
        ),
      );
    },
  );
}

class const _GripClipper({required final double x, required final bool isStart})
    extends CustomClipper<Rect> {
  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(x - (isStart ? 34 : 10), 0, 44, size.height);

  @override
  bool shouldReclip(_GripClipper oldClipper) =>
      x != oldClipper.x || isStart != oldClipper.isStart;
}

class const _Grip({
  required final double x,
  required final bool isStart,
  required final bool isHeld,
}) extends StatelessWidget {
  static const double _width = 8;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned(
        left: isStart ? x - _width : x,
        width: _width,
        top: 0,
        bottom: 0,
        child: DecoratedBox(
          decoration: BoxDecoration(
            // The ring of the keyboard goes around all of the drag, out of
            // sight.
            color: isHeld || Focus.of(context).hasPrimaryFocus
                ? context.colors.focus
                : context.colors.ink,
            borderRadius: BorderRadius.circular(_width / 2),
          ),
        ),
      ),
    ],
  );
}
