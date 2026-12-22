import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/theme/theme.dart';

/// The pieces every tab of the edit panel shares (SEG-233, `PanelFx`,
/// `PanelMix`): the value tiles, the encoder strip, the tabs and the close
/// button.

/// One value tile: its name, its value and a bar.
@immutable
class EditTileData {
  /// Creates an [EditTileData].
  const new({
    required this.name,
    required this.value,
    required this.fraction,
    this.off = false,
  });

  /// The tile's name.
  final String name;

  /// The value as it reads.
  final String value;

  /// Where the value sits in its range, `0..1`, for the bar.
  final double fraction;

  /// Whether the value means off: it reads grey.
  final bool off;
}

/// The tiles, three across and two down per screenful, the focused one
/// outlined in sky. A tap focuses a tile; a drag across it changes it.
class EditTileGrid extends StatelessWidget {
  /// Creates an [EditTileGrid].
  const new({
    required this.tiles,
    required this.focused,
    required this.onFocus,
    required this.onDrag,
    this.onTap,
    super.key,
  });

  /// The tiles, in order.
  final List<EditTileData> tiles;

  /// The tile the encoder turns.
  final int focused;

  /// Focuses tile `index`: a drag's start, and a tap without [onTap].
  final ValueChanged<int> onFocus;

  /// A tap on tile `index`, which may do more than focus it (step a
  /// focused tile that has no range). Null: a tap focuses.
  final ValueChanged<int>? onTap;

  /// A drag across tile `index` moved it by `delta` of its range.
  final void Function(int index, double delta) onDrag;

  /// The gap between tiles.
  static const double gap = 12;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = (constraints.maxWidth - 2 * gap) / 3;
      // One row of tiles fills the area (Delay's three); more take two rows
      // in view and scroll.
      final rows = math.max((tiles.length / 3).ceil(), 1);
      final shown = math.min(rows, 2);
      final height = (constraints.maxHeight - (shown - 1) * gap) / shown;
      return SingleChildScrollView(
        child: SizedBox(
          height: rows * (height + gap) - gap,
          child: Stack(
            children: [
              for (var i = 0; i < tiles.length; i++)
                Positioned(
                  left: (i % 3) * (width + gap),
                  top: (i ~/ 3) * (height + gap),
                  width: width,
                  height: height,
                  child: _EditTile(
                    key: ValueKey(('edit_tile', i)),
                    tile: tiles[i],
                    focused: i == focused,
                    onTap: () => (onTap ?? onFocus)(i),
                    onDragStart: () => onFocus(i),
                    onDrag: (dx) => onDrag(i, dx / width),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _EditTile extends StatelessWidget {
  const new({
    required this.tile,
    required this.focused,
    required this.onTap,
    required this.onDragStart,
    required this.onDrag,
    super.key,
  });

  final EditTileData tile;
  final bool focused;
  final VoidCallback onTap;
  final VoidCallback onDragStart;
  final ValueChanged<double> onDrag;

  @override
  Widget build(BuildContext context) => GestureDetector(
    // A drag only focuses: stepping is a tap's.
    onHorizontalDragStart: (_) => onDragStart(),
    onHorizontalDragUpdate: (details) => onDrag(details.delta.dx),
    child: StageTap(
      semanticLabel: '${tile.name}, ${tile.value}',
      selected: focused,
      borderRadius: 14,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        decoration: BoxDecoration(
          color: StagePalette.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: focused ? StagePalette.sky : StagePalette.tileEdge,
            width: 2,
          ),
          boxShadow: [
            if (focused)
              const BoxShadow(color: StagePalette.skyGlow, spreadRadius: 3),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            AppText(
              tile.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: StagePalette.muted,
                fontSize: 22,
                fontWeight: FontWeight.w600,
              ),
            ),
            AppText(
              tile.value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: tile.off ? StagePalette.bar : StagePalette.ink,
                fontSize: 36,
                fontWeight: FontWeight.w800,
                height: 1,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            _ValueBar(
              fraction: tile.fraction,
              color: focused ? StagePalette.sky : StagePalette.bar,
            ),
          ],
        ),
      ),
    ),
  );
}

class _ValueBar extends StatelessWidget {
  const new({required this.fraction, required this.color});

  final double fraction;
  final Color color;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(4),
    child: SizedBox(
      height: 8,
      child: ColoredBox(
        color: StagePalette.meterTrack,
        child: Align(
          alignment: Alignment.centerLeft,
          child: FractionallySizedBox(
            widthFactor: fraction.clamp(0.0, 1.0),
            heightFactor: 1,
            child: ColoredBox(color: color),
          ),
        ),
      ),
    ),
  );
}

/// The strip at the panel's foot: what the encoder holds, its ring, and what
/// turning and pushing do.
class EncoderStrip extends StatelessWidget {
  /// Creates an [EncoderStrip].
  const new({
    required this.label,
    required this.hint,
    required this.fraction,
    super.key,
  });

  /// What the encoder holds: `Delay · Time`.
  final String label;

  /// What turning and pushing do.
  final String hint;

  /// The held value's place in its range, for the ring; null draws none.
  final double? fraction;

  @override
  Widget build(BuildContext context) => Container(
    key: const Key('edit_panel_encoder'),
    height: 76,
    padding: const EdgeInsets.symmetric(horizontal: 16),
    decoration: BoxDecoration(
      color: StagePalette.skyGround,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: StagePalette.sky, width: 2),
    ),
    child: Row(
      spacing: 18,
      children: [
        SizedBox.square(
          dimension: 44,
          child: CustomPaint(painter: _RingPainter(fraction ?? 0)),
        ),
        AppText(
          context.l10n.editPanelEncoder,
          style: const TextStyle(color: StagePalette.muted, fontSize: 24),
        ),
        Expanded(
          child: AppText(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: StagePalette.ink,
              fontSize: 28,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        AppText(
          hint,
          maxLines: 1,
          style: const TextStyle(color: StagePalette.muted, fontSize: 22),
        ),
      ],
    ),
  );
}

class _RingPainter extends CustomPainter {
  const new(this.fraction);

  final double fraction;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final rect = Rect.fromCircle(center: center, radius: 17);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, 17, paint..color = StagePalette.skyTrack);
    final sweep = 2 * math.pi * fraction.clamp(0.0, 1.0);
    if (sweep > 0) {
      canvas.drawArc(
        rect,
        -math.pi / 2,
        sweep,
        false,
        paint..color = StagePalette.sky,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      oldDelegate.fraction != fraction;
}

/// The panel's tabs in their dark pill, the chosen one white.
class EditPanelTabs<T> extends StatelessWidget {
  /// Creates an [EditPanelTabs].
  const new({
    required this.tabs,
    required this.value,
    required this.onChanged,
    super.key,
  });

  /// Each tab and its word.
  final List<(T, String)> tabs;

  /// The tab showing.
  final T value;

  /// Shows a tab.
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(
      color: StagePalette.well,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        for (final (tab, word) in tabs)
          StageTap(
            key: ValueKey(('edit_panel_tab', tab)),
            semanticLabel: word,
            selected: tab == value,
            borderRadius: 10,
            onTap: () => onChanged(tab),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
              decoration: BoxDecoration(
                color: tab == value ? StagePalette.ink : StagePalette.clear,
                borderRadius: BorderRadius.circular(10),
              ),
              child: AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                style: TextStyle(
                  color: tab == value ? StagePalette.band : StagePalette.muted,
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  fontFamily: SurfaceTheme.displayFont,
                ),
                child: AppText(word),
              ),
            ),
          ),
      ],
    ),
  );
}

/// The 64 × 64 close button at the panel's top right.
class EditPanelCloseButton extends StatelessWidget {
  /// Creates an [EditPanelCloseButton].
  const new({required this.onTap, super.key});

  /// Closes the panel.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => StageTap(
    key: const Key('edit_panel_close'),
    semanticLabel: context.l10n.editPanelClose,
    borderRadius: 14,
    onTap: onTap,
    child: Container(
      width: 64,
      height: 64,
      decoration: BoxDecoration(
        color: StagePalette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: StagePalette.edge, width: 2),
      ),
      child: const Center(
        child: StageGlyphView(
          glyph: StageGlyph.close,
          color: StagePalette.ink,
          size: 28,
          stroke: 2.4,
        ),
      ),
    ),
  );
}

/// A row of the options popover or a setting: its label at the left, what
/// it holds at the right, 72 high with a rule under it.
class EditOptionRow extends StatelessWidget {
  /// Creates an [EditOptionRow].
  const new({
    required this.label,
    this.trailing,
    this.onTap,
    this.last = false,
    this.destructive = false,
    super.key,
  });

  /// The row's words.
  final String label;

  /// Whether the row deletes or removes something: its words are red, in
  /// the surface's rec colour.
  final bool destructive;

  /// What sits at the right.
  final Widget? trailing;

  /// What a tap on the row does.
  final VoidCallback? onTap;

  /// Whether it is the last row, with no rule under it.
  final bool last;

  @override
  Widget build(BuildContext context) {
    final row = Container(
      constraints: const BoxConstraints(minHeight: 72),
      decoration: BoxDecoration(
        border: last
            ? null
            : const Border(
                bottom: BorderSide(color: StagePalette.divider, width: 2),
              ),
      ),
      child: Row(
        spacing: 16,
        children: [
          Expanded(
            child: AppText(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: destructive ? context.surface.rec : StagePalette.ink,
                fontSize: 26,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
    if (onTap == null) return row;
    return StageTap(
      row: true,
      semanticLabel: label,
      borderRadius: 8,
      onTap: onTap,
      child: row,
    );
  }
}

/// A switch, the app's one switch (Setup's): a 96 × 52 track, white when
/// on with its dark 40 knob at the right, dark when off with a grey knob at
/// the left. It moves over 160 ms.
class EditToggle extends StatelessWidget {
  /// Creates an [EditToggle].
  const new({required this.on, super.key});

  /// Whether it is on.
  final bool on;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    const duration = Duration(milliseconds: 160);
    return AnimatedContainer(
      duration: duration,
      curve: Curves.easeOut,
      width: 96,
      height: 52,
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: on ? surface.textPrimary : surface.control,
        borderRadius: BorderRadius.circular(26),
      ),
      child: AnimatedAlign(
        duration: duration,
        curve: Curves.easeOut,
        alignment: on ? Alignment.centerRight : Alignment.centerLeft,
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOut,
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: on ? surface.background : surface.textTertiary,
            shape: BoxShape.circle,
          ),
        ),
      ),
    );
  }
}

/// Fades a scroll view's cards out at an edge that has more beyond it: the
/// right edge (or the bottom, along a vertical [axis]) while cards follow,
/// the left (the top) once it has scrolled past its start. Each fade follows
/// the scroll position and eases in and out (160 ms, or at once with reduced
/// motion).
class ScrollEdgeFade extends StatefulWidget {
  /// Creates a [ScrollEdgeFade] around [child], a scroll view along [axis].
  const new({required this.child, this.axis = Axis.horizontal, super.key});

  /// The width a fade takes at an edge.
  static const double width = 64;

  /// The height a fade takes at the top or bottom.
  static const double height = 40;

  /// The way [child] scrolls.
  final Axis axis;

  /// The scroll view.
  final Widget child;

  @override
  State<ScrollEdgeFade> createState() => _ScrollEdgeFadeState();
}

class _ScrollEdgeFadeState extends State<ScrollEdgeFade> {
  bool _left = false;
  bool _right = false;

  bool _read(ScrollMetrics metrics) {
    if (metrics.axis != widget.axis) return false;
    final left = metrics.extentBefore > 0.5;
    final right = metrics.extentAfter > 0.5;
    if (left != _left || right != _right) {
      setState(() {
        _left = left;
        _right = right;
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
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: _left ? 1 : 0),
          duration: duration,
          curve: Curves.easeOut,
          builder: (context, left, child) => TweenAnimationBuilder<double>(
            tween: Tween(end: _right ? 1 : 0),
            duration: duration,
            curve: Curves.easeOut,
            builder: (context, right, child) => EdgeFadeMask(
              left: left,
              right: right,
              axis: widget.axis,
              child: child!,
            ),
            child: child,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Masks [child] to transparent over [ScrollEdgeFade.width] at its sides:
/// [left] and [right] are each fade's strength, 0 (none) to 1 (gone at the
/// edge). Along a vertical [axis] they are its top and bottom, over
/// [ScrollEdgeFade.height].
class EdgeFadeMask extends StatelessWidget {
  /// Creates an [EdgeFadeMask].
  const new({
    required this.left,
    required this.right,
    required this.child,
    this.axis = Axis.horizontal,
    super.key,
  });

  /// Which edges fade.
  final Axis axis;

  /// The left fade's strength.
  final double left;

  /// The right fade's strength.
  final double right;

  /// What fades.
  final Widget child;

  @override
  Widget build(BuildContext context) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (bounds) {
      final across = axis == Axis.horizontal;
      final length = across ? bounds.width : bounds.height;
      final fade = across ? ScrollEdgeFade.width : ScrollEdgeFade.height;
      final edge = length <= 0 ? 0.0 : math.min(fade / length, 0.5);
      // Only the alpha masks; the colour never shows.
      return LinearGradient(
        begin: across ? Alignment.centerLeft : Alignment.topCenter,
        end: across ? Alignment.centerRight : Alignment.bottomCenter,
        colors: [
          StagePalette.ink.withValues(alpha: 1 - left),
          StagePalette.ink,
          StagePalette.ink,
          StagePalette.ink.withValues(alpha: 1 - right),
        ],
        stops: [0, edge, 1 - edge, 1],
      ).createShader(bounds);
    },
    child: child,
  );
}
