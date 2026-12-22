import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/model/capture_count.dart';
import 'package:segno/looper/view/live_take.dart';
import 'package:segno/looper/view/track_column.dart' show TrackBarSegments;
import 'package:segno/theme/theme.dart';

/// A recording take's bars as blocks (`TrackTakeBars`): one per bar so far
/// with the last one filling, one per bar of a take whose length is set, or
/// one full block while nothing counts its bars. When a bar joins, the
/// blocks before it narrow to make room for it.
class TakeBarSegments extends StatelessWidget {
  /// Creates a [TakeBarSegments] in the track column's size.
  const new({
    required this.channel,
    required this.colour,
    this.height = TrackBarSegments.height,
    this.gap = 6,
    this.radius = 4,
    super.key,
  });

  /// The recording track's channel.
  final int channel;

  /// The blocks' fill.
  final Color colour;

  /// The blocks' height.
  final double height;

  /// The gap between two blocks.
  final double gap;

  /// The blocks' corner radius.
  final double radius;

  /// How long the blocks take to make room for a new one.
  static const Duration join = Duration(milliseconds: 200);

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: LiveTake<TakeBlocks>(
      channel: channel,
      select: (take) => take.blocks,
      builder: (context, blocks) => TweenAnimationBuilder<double>(
        tween: Tween(end: blocks.bars.toDouble()),
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : join,
        curve: Curves.easeOutCubic,
        builder: (context, bars, _) => CustomPaint(
          size: Size.infinite,
          painter: TakeBlocksPainter(
            bars: bars,
            filled: blocks.filled >= blocks.bars
                ? double.infinity
                : blocks.filled,
            colour: colour,
            gap: gap,
            radius: radius,
          ),
        ),
      ),
    ),
  );
}

/// Paints a take's blocks across the row. Between two whole counts the last
/// block is part way in at the right edge and the others are part way to
/// their new width.
class TakeBlocksPainter extends CustomPainter {
  /// Creates a [TakeBlocksPainter].
  const new({
    required this.bars,
    required this.filled,
    required this.colour,
    required this.gap,
    required this.radius,
  });

  /// The bars drawn; not whole while one joins or leaves.
  final double bars;

  /// The bars filled, or infinity for all of them.
  final double filled;

  /// The fill.
  final Color colour;

  /// The gap between two blocks.
  final double gap;

  /// The corner radius.
  final double radius;

  /// Each block across [width] and how much of it is filled, `0..1`. Past
  /// [TrackBarSegments.maxSegments] bars the row keeps that many blocks,
  /// each an equal share of the bars.
  List<({double left, double right, double fill})> blocksIn(double width) {
    final span = math.min(bars, TrackBarSegments.maxSegments.toDouble());
    final step = (width + gap) / span;
    final full = filled * span / bars;
    return [
      for (var i = 0; i < span.ceil(); i++)
        if (i * step < width)
          (
            left: i * step,
            right: math.min(width, (i + 1) * step - gap),
            fill: (full - i).clamp(0.0, 1.0),
          ),
    ];
  }

  @override
  void paint(Canvas canvas, Size size) {
    final ground = Paint()..color = StagePalette.segment;
    final fill = Paint()..color = colour;
    for (final block in blocksIn(size.width)) {
      final rect = Rect.fromLTRB(block.left, 0, block.right, size.height);
      canvas
        ..save()
        ..clipRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)))
        ..drawRect(rect, ground)
        ..drawRect(
          Rect.fromLTWH(rect.left, 0, rect.width * block.fill, size.height),
          fill,
        )
        ..restore();
    }
  }

  @override
  bool shouldRepaint(TakeBlocksPainter oldDelegate) =>
      oldDelegate.bars != bars ||
      oldDelegate.filled != filled ||
      oldDelegate.colour != colour ||
      oldDelegate.gap != gap ||
      oldDelegate.radius != radius;
}
