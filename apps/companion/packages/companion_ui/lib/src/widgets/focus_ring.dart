import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:flutter/widgets.dart';

/// Draws the blue ring of the design around [child] while the keyboard is on
/// it. A finger never makes the ring show.
class FocusRing extends StatefulWidget {
  /// Creates a [FocusRing].
  const new({
    required this.radius,
    required this.child,
    this.always = false,
    super.key,
  });

  /// The corner of [child].
  final double radius;

  /// Whether the ring also shows after a tap, as it does on a field that is
  /// being typed in.
  final bool always;

  /// What is in it.
  final Widget child;

  @override
  State<FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<FocusRing> {
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_onMode);
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_onMode);
    super.dispose();
  }

  void _onMode(FocusHighlightMode _) {
    if (_focused) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final shown =
        _focused &&
        (widget.always ||
            FocusManager.instance.highlightMode ==
                FocusHighlightMode.traditional);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      onFocusChange: (focused) => setState(() => _focused = focused),
      child: CustomPaint(
        foregroundPainter: shown
            ? _RingPainter(color: context.colors.focus, radius: widget.radius)
            : null,
        child: widget.child,
      ),
    );
  }
}

class const _RingPainter({
  required final Color color,
  required final double radius,
}) extends CustomPainter {
  static const double _width = 3;
  static const double _gap = 2;

  @override
  void paint(Canvas canvas, Size size) {
    const out = _gap + _width / 2;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        (Offset.zero & size).inflate(out),
        Radius.circular(radius + out),
      ),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = _width,
    );
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      color != oldDelegate.color || radius != oldDelegate.radius;
}
