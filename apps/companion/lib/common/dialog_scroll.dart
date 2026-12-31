import 'dart:math' as math;

import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/widgets.dart';

/// What scrolls in a dialog. It is as high as [slivers] need, up to the room
/// there is, and builds only what is in sight and a little around it.
class const DialogScroll({required final List<Widget> slivers, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => ClipRect(
    clipper: const _RingClipper(),
    child: CustomScrollView(
      shrinkWrap: true,
      clipBehavior: Clip.none,
      slivers: slivers,
    ),
  );
}

/// Leaves room for the ring of the keyboard, which goes around what it is on.
class const _RingClipper() extends CustomClipper<Rect> {
  @override
  Rect getClip(Size size) => (Offset.zero & size).inflate(6);

  @override
  bool shouldReclip(_RingClipper oldClipper) => false;
}

/// Tiles in rows of equal columns: two on a phone, elsewhere as many as fit.
/// Those of a row are as high as the highest, so a long name can go on in a
/// second line.
class const TileRows({
  required final int count,

  /// The least width of a tile, except on a phone.
  required final double tileWidth,

  /// The room between two rows.
  required final double rowGap,
  required final Widget Function(BuildContext context, int index) builder,
  super.key,
}) extends StatelessWidget {
  static const double _gap = 8;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, constraints) {
      final columns = context.isWide
          ? math.max(
              1,
              (constraints.crossAxisExtent + _gap) ~/ (tileWidth + _gap),
            )
          : 2;
      return SliverList.builder(
        itemCount: (count / columns).ceil(),
        itemBuilder: (context, row) => Padding(
          padding: EdgeInsets.only(top: row == 0 ? 0 : rowGap),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: _gap,
              children: [
                for (var column = 0; column < columns; column++)
                  Expanded(
                    child: switch (row * columns + column) {
                      final index when index < count => builder(context, index),
                      _ => const SizedBox.shrink(),
                    },
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
