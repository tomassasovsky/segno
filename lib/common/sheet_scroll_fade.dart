import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/theme.dart';

/// Fades a sheet's vertical list out at an edge that has more beyond it:
/// the bottom while rows follow, the top once it has scrolled past its
/// start. Each fade eases in and out over 160 ms, or at once with reduced
/// motion.
class SheetScrollFade extends StatefulWidget {
  /// Creates a [SheetScrollFade] around [child], a vertical scroll view.
  const new({required this.child, super.key});

  /// The height a fade takes at an edge.
  static const double height = 48;

  /// The scroll view.
  final Widget child;

  @override
  State<SheetScrollFade> createState() => _SheetScrollFadeState();
}

class _SheetScrollFadeState extends State<SheetScrollFade> {
  bool _above = false;
  bool _below = false;

  bool _read(ScrollMetrics metrics) {
    final above = metrics.extentBefore > 0.5;
    final below = metrics.extentAfter > 0.5;
    if (above != _above || below != _below) {
      setState(() {
        _above = above;
        _below = below;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 160);
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) =>
          notification.depth == 0 && _read(notification.metrics),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (notification) =>
            notification.depth == 0 && _read(notification.metrics),
        child: TweenAnimationBuilder<Offset>(
          // The two strengths, 0 (none) to 1 (gone at the edge).
          tween: Tween(end: Offset(_above ? 1 : 0, _below ? 1 : 0)),
          duration: duration,
          curve: Curves.easeOut,
          builder: (context, fade, child) => ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (bounds) {
              final edge = bounds.height <= 0
                  ? 0.0
                  : math.min(SheetScrollFade.height / bounds.height, 0.5);
              // Only the alpha masks; the colour never shows.
              return LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  context.stagePalette.ink.withValues(alpha: 1 - fade.dx),
                  context.stagePalette.ink,
                  context.stagePalette.ink,
                  context.stagePalette.ink.withValues(alpha: 1 - fade.dy),
                ],
                stops: [0, edge, 1 - edge, 1],
              ).createShader(bounds);
            },
            child: child,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}
