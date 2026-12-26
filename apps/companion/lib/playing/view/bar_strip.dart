import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// A line for each bar of the shared loop, which fills as the bar passes. They
/// are empty while nothing plays.
///
/// It says nothing to a screen reader: the button beside it says whether the
/// music plays.
class const BarStrip({
  /// How many bars the loop has.
  required final int bars,

  /// Where the loop is, or null without one.
  required final LoopAnchor? loop,

  /// The time that [loop] is on, in µs.
  required final ValueGetter<int> now,
  super.key,
}) extends StatefulWidget {
  @override
  State<BarStrip> createState() => _BarStripState();
}

class _BarStripState extends State<BarStrip>
    with SingleTickerProviderStateMixin {
  /// How many bars have passed.
  final ValueNotifier<double> _passed = ValueNotifier(0);
  late final Ticker _ticker = createTicker((_) => _place());
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context);
    _run();
  }

  @override
  void didUpdateWidget(BarStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    _run();
  }

  void _run() {
    final runs = widget.loop?.running ?? false;
    if (runs && !_ticker.isActive) {
      _ticker.start();
    } else if (!runs) {
      _ticker.stop();
    }
    _place();
  }

  // From the loop itself in every frame. Nothing adds up, so a frame that is
  // late or missing moves nothing.
  void _place() {
    final loop = widget.loop;
    if (loop == null || !loop.running) {
      _passed.value = 0;
      return;
    }
    final passed = loop.positionAt(widget.now()) * widget.bars;
    // Without motion the bar that plays is full at once.
    _passed.value = _still ? passed.floor() + 1.0 : passed;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _passed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      size: Size(double.infinity, context.scale(3)),
      painter: BarStripPainter(
        bars: widget.bars,
        passed: _passed,
        fill: context.colors.ink,
        ground: context.colors.faderWell,
      ),
    ),
  );
}

@visibleForTesting
class BarStripPainter extends CustomPainter {
  new({
    required this.bars,
    required this.passed,
    required this.fill,
    required this.ground,
  }) : super(repaint: passed);

  static const double _gap = 4;

  final int bars;

  /// How many of the [bars] have passed.
  final ValueListenable<double> passed;
  final Color fill;
  final Color ground;

  @override
  void paint(Canvas canvas, Size size) {
    final width = (size.width - _gap * (bars - 1)) / bars;
    final corner = Radius.circular(size.height);
    for (var bar = 0; bar < bars; bar++) {
      final left = bar * (width + _gap);
      final line = RRect.fromLTRBR(left, 0, left + width, size.height, corner);
      canvas.drawRRect(line, Paint()..color = ground);
      final part = clampDouble(passed.value - bar, 0, 1);
      if (part == 0) continue;
      canvas
        ..save()
        ..clipRect(Rect.fromLTWH(left, 0, width * part, size.height))
        ..drawRRect(line, Paint()..color = fill)
        ..restore();
    }
  }

  @override
  bool shouldRepaint(BarStripPainter oldDelegate) =>
      bars != oldDelegate.bars ||
      passed != oldDelegate.passed ||
      fill != oldDelegate.fill ||
      ground != oldDelegate.ground;
}
