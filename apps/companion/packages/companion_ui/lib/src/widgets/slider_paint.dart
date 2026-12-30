import 'package:companion_ui/src/theme/companion_slider_look.dart';
import 'package:companion_ui/src/widgets/slider_motion.dart';
import 'package:flutter/widgets.dart';

/// Draws a part of a slider on a layer of its own, again in each frame that its
/// motion tells of. It keeps the painter, with the light that is made once,
/// until the painter would look different.
class SliderPaint extends StatefulWidget {
  /// Creates a [SliderPaint].
  const new({required this.painter, super.key});

  /// Draws it.
  final SliderPainter painter;

  @override
  State<SliderPaint> createState() => _SliderPaintState();
}

class _SliderPaintState extends State<SliderPaint> {
  late SliderPainter _painter = widget.painter;

  @override
  void didUpdateWidget(SliderPaint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.painter.shouldRepaint(_painter)) _painter = widget.painter;
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(size: Size.infinite, painter: _painter),
  );
}

/// What all painters of a slider are made with.
abstract class SliderPainter extends CustomPainter {
  /// Creates a [SliderPainter] that draws again with [motion].
  new({required this.motion, required this.look, required this.color})
    : super(repaint: motion);

  /// How the slider stands.
  final SliderMotion motion;

  /// What it looks like.
  final CompanionSliderLook look;

  /// The colour of the fill.
  final Color color;

  Size? _size;

  /// Makes what is the same in each frame, for a slider of [size].
  void prepare(Size size);

  /// Draws this frame.
  void draw(Canvas canvas);

  @override
  void paint(Canvas canvas, Size size) {
    if (size != _size) {
      _size = size;
      prepare(size);
    }
    draw(canvas);
  }

  @override
  bool shouldRepaint(SliderPainter oldDelegate) =>
      motion != oldDelegate.motion ||
      look != oldDelegate.look ||
      color != oldDelegate.color;
}
