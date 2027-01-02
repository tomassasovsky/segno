import 'dart:math' as math;

import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Tiles in a row, of which one is chosen. They share the width of a wide
/// screen, and scroll where there is no room for all, as on a phone.
class const TileStrip({
  required final int count,

  /// The index of the chosen tile. Null or -1 when none is.
  required final int? chosen,

  /// The room before a tile, by its index.
  required final double Function(int index) before,

  /// The least width of a tile where all are in sight.
  required final double leastTile,
  required final IndexedWidgetBuilder tileAt,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final gaps = [for (var index = 0; index < count; index++) before(index)]
        .fold<double>(0, (sum, gap) => sum + gap);
    return LayoutBuilder(
      builder: (context, constraints) =>
          context.isWide && constraints.maxWidth - gaps >= leastTile * count
          ? Row(
              children: [
                for (var index = 0; index < count; index++) ...[
                  SizedBox(width: before(index)),
                  Expanded(child: tileAt(context, index)),
                ],
              ],
            )
          : _ScrollingTiles(
              count: count,
              chosen: chosen ?? -1,
              before: before,
              tileAt: tileAt,
            ),
    );
  }
}

/// The chosen one is in sight, also when another page chose it.
class const _ScrollingTiles({
  required final int count,
  required final int chosen,
  required final double Function(int index) before,
  required final IndexedWidgetBuilder tileAt,
}) extends StatefulWidget {
  @override
  State<_ScrollingTiles> createState() => _ScrollingTilesState();
}

class _ScrollingTilesState extends State<_ScrollingTiles> {
  static const double _tile = 74;
  static const double _edge = 12;

  late final ScrollController _scroll = ScrollController(
    onAttach: (_) => _showChosen(),
  );

  @override
  void didUpdateWidget(_ScrollingTiles oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chosen != widget.chosen) _showChosen();
  }

  void _showChosen() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _show(widget.chosen);
  });

  void _show(int index) {
    if (index < 0 || !_scroll.hasClients) return;
    var left = 0.0;
    for (var i = 0; i <= index; i++) {
      left += widget.before(i) + (i < index ? _tile : 0);
    }
    final position = _scroll.position;
    // With the edge before it and after it.
    final least = left + _tile + _edge * 2 - position.viewportDimension;
    final to = clampDouble(position.pixels, math.min(least, left), left);
    if (to != position.pixels) position.jumpTo(to);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListView.builder(
    controller: _scroll,
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: _edge),
    itemCount: widget.count,
    itemBuilder: (context, index) => Padding(
      padding: EdgeInsets.only(left: widget.before(index)),
      child: SizedBox(width: _tile, child: widget.tileAt(context, index)),
    ),
  );
}
