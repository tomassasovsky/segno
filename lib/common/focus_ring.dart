import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/theme.dart';

/// Marks the control the console's knob is on: a sky ring around [child]
/// while the nearest [Focus] above it holds the focus.
///
/// Every control the knob can land on shows this one mark, on itself, so a
/// block of several controls says which of them a press would take.
///
/// The ring shows while the knob or a keyboard moves the focus. A touch hides
/// it, as a finger needs no pointer, and the next turn shows it again
/// (`EncoderNavigation`).
class FocusRing extends StatefulWidget {
  /// Creates a [FocusRing] around [child].
  const new({
    required this.child,
    this.radius = 12,
    this.gap = const EdgeInsets.all(4),
    this.focusNode,
    super.key,
  });

  /// The control.
  final Widget child;

  /// The control's own corner radius.
  final double radius;

  /// The space between the control's edge and the ring. A negative one draws
  /// the ring over the control, where its neighbours leave no room around it.
  final EdgeInsets gap;

  /// The control's own node, for a ring around a control that keeps its
  /// [Focus] inside itself; null marks the nearest one above.
  final FocusNode? focusNode;

  /// How thick the ring is.
  static const double width = 3;

  /// The gap of a control whose ring lies on its own edge.
  static const EdgeInsets inside = EdgeInsets.all(-width);

  @override
  State<FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<FocusRing> {
  bool _pointing =
      FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_modeChanged);
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_modeChanged);
    super.dispose();
  }

  void _modeChanged(FocusHighlightMode mode) =>
      setState(() => _pointing = mode == FocusHighlightMode.traditional);

  @override
  Widget build(BuildContext context) {
    final color = context.surface.encoderFocus;
    final node = widget.focusNode ?? Focus.of(context);
    return ListenableBuilder(
      listenable: node,
      builder: (context, child) => CustomPaint(
        foregroundPainter: _RingPainter(
          color: _pointing && node.hasPrimaryFocus ? color : null,
          radius: widget.radius,
          gap: widget.gap,
        ),
        child: child,
      ),
      child: widget.child,
    );
  }
}

class _RingPainter extends CustomPainter {
  const new({required this.color, required this.radius, required this.gap});

  /// The ring's colour, or null for no ring.
  final Color? color;
  final double radius;
  final EdgeInsets gap;

  @override
  void paint(Canvas canvas, Size size) {
    final color = this.color;
    if (color == null) return;
    const half = FocusRing.width / 2;
    final ring = gap.inflateRect(Offset.zero & size).inflate(half);
    canvas.drawRRect(
      RRect.fromRectAndRadius(ring, Radius.circular(radius + gap.top + half)),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = FocusRing.width,
    );
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.radius != radius ||
      oldDelegate.gap != gap;
}
