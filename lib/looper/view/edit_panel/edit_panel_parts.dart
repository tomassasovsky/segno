import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:segno/common/double_tap.dart';
import 'package:segno/common/edge_fade_mask.dart';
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
    this.choice,
  });

  /// The tile's name.
  final String name;

  /// The value as it reads.
  final String value;

  /// Where the value sits in its range, `0..1`, for the bar; null for an
  /// on or off setting, whose tile has no bar.
  final double? fraction;

  /// Whether the value means off: it reads grey.
  final bool off;

  /// What the value counts in, a choice beside it, or null.
  final Widget? choice;
}

/// A line of text that shrinks to fit its room, down to [least] of its size,
/// and is cut only past that.
class FitText extends StatelessWidget {
  /// Creates a [FitText].
  const new(
    this.text, {
    required this.style,
    this.least = 0.7,
    this.lines = 1,
    super.key,
  });

  /// The words.
  final String text;

  /// How they are drawn when there is room.
  final TextStyle style;

  /// The least part of the size it shrinks to.
  final double least;

  /// The most lines it takes once it is that small.
  final int lines;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: constraints.maxWidth / least),
        child: AppText(
          text,
          maxLines: lines,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
      ),
    ),
  );
}

/// The tiles, the focused one outlined in sky: three across, and more only
/// when that keeps them all in view. A tap focuses a tile; a drag across it
/// changes it.
class EditTileGrid extends StatelessWidget {
  /// Creates an [EditTileGrid].
  const new({
    required this.tiles,
    required this.focused,
    required this.onFocus,
    required this.onDrag,
    required this.onReset,
    this.onTap,
    this.columns,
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

  /// A double tap on tile `index`: back to its default.
  final ValueChanged<int> onReset;

  /// How many tiles go across, or null to fit them.
  final int? columns;

  /// The gap between tiles.
  static const double gap = 12;

  /// The least height a tile's name, value and bar take.
  static const double _leastHeight = 104;

  /// The most tiles across when they are fitted.
  static const int _mostColumns = 6;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final room = constraints.maxHeight;
      final fits = room >= 2 * _leastHeight + gap ? 2 : 1;
      final across =
          columns ?? (tiles.length / fits).ceil().clamp(3, _mostColumns);
      final width = (constraints.maxWidth - (across - 1) * gap) / across;
      final rows = math.max((tiles.length / across).ceil(), 1);
      final shown = math.min(rows, fits);
      final height = (room - (shown - 1) * gap) / shown;
      return ScrollEdgeFade(
        axis: Axis.vertical,
        child: SingleChildScrollView(
          // The focused tile's glow reaches past the row's sides.
          clipBehavior: rows > shown ? Clip.hardEdge : Clip.none,
          child: SizedBox(
            height: rows * (height + gap) - gap,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                for (var i = 0; i < tiles.length; i++)
                  Positioned(
                    left: (i % across) * (width + gap),
                    top: (i ~/ across) * (height + gap),
                    width: width,
                    height: height,
                    child: _EditTile(
                      key: ValueKey(('edit_tile', i)),
                      tile: tiles[i],
                      focused: i == focused,
                      onTap: () => (onTap ?? onFocus)(i),
                      onDragStart: () => onFocus(i),
                      onDrag: (dx) => onDrag(i, dx / width),
                      onReset: () => onReset(i),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _EditTile extends StatefulWidget {
  const new({
    required this.tile,
    required this.focused,
    required this.onTap,
    required this.onDragStart,
    required this.onDrag,
    required this.onReset,
    super.key,
  });

  final EditTileData tile;
  final bool focused;
  final VoidCallback onTap;
  final VoidCallback onDragStart;
  final ValueChanged<double> onDrag;
  final VoidCallback onReset;

  @override
  State<_EditTile> createState() => _EditTileState();
}

class _EditTileState extends State<_EditTile> {
  final DoubleTap _taps = DoubleTap();

  @override
  Widget build(BuildContext context) {
    final _EditTile(:tile, :focused, :onTap) = widget;
    final body = Listener(
      onPointerDown: (event) {
        if (_taps.pressed(event)) widget.onReset();
      },
      onPointerMove: _taps.moved,
      child: GestureDetector(
        // A drag only focuses: stepping is a tap's.
        onHorizontalDragStart: (_) => widget.onDragStart(),
        onHorizontalDragUpdate: (details) {
          widget.onDrag(details.delta.dx);
        },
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
              color: context.stagePalette.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: focused
                    ? context.stagePalette.sky
                    : context.stagePalette.tileEdge,
                width: 2,
              ),
              boxShadow: [
                if (focused)
                  BoxShadow(
                    color: context.stagePalette.skyGlow,
                    spreadRadius: 3,
                  ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                FitText(
                  tile.name,
                  style: TextStyle(
                    color: context.stagePalette.muted,
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                FitText(
                  tile.value,
                  style: TextStyle(
                    color: tile.off
                        ? context.stagePalette.bar
                        : context.stagePalette.ink,
                    fontSize: 36,
                    fontWeight: FontWeight.w800,
                    height: 1,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (tile.fraction case final fraction?)
                  _ValueBar(
                    fraction: fraction,
                    color: focused
                        ? context.stagePalette.sky
                        : context.stagePalette.bar,
                  )
                else
                  const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
    final choice = tile.choice;
    if (choice == null) return body;
    // Over the tile and not in it: a touch on the choice is not one on the
    // tile, and a screen reader finds both.
    return Stack(
      children: [
        Positioned.fill(child: body),
        Positioned(
          // Between the value, which stays on the other tiles' line, and the
          // bar; the middle of the tile stays its own to tap.
          left: 20,
          right: 20,
          bottom: 26,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: choice,
          ),
        ),
      ],
    );
  }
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
        color: context.stagePalette.meterTrack,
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
    padding: const EdgeInsets.symmetric(horizontal: 18),
    decoration: BoxDecoration(
      color: context.stagePalette.skyGround,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: context.stagePalette.sky, width: 2),
    ),
    child: Row(
      spacing: 18,
      children: [
        SizedBox.square(
          dimension: 44,
          child: CustomPaint(
            painter: _RingPainter(
              fraction ?? 0,
              stagePalette: context.stagePalette,
            ),
          ),
        ),
        AppText(
          context.l10n.editPanelEncoder,
          style: TextStyle(color: context.stagePalette.muted, fontSize: 24),
        ),
        Expanded(
          child: FitText(
            label,
            style: TextStyle(
              color: context.stagePalette.ink,
              fontSize: 28,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        AppText(
          hint,
          maxLines: 1,
          style: TextStyle(color: context.stagePalette.muted, fontSize: 22),
        ),
      ],
    ),
  );
}

class _RingPainter extends CustomPainter {
  const new(this.fraction, {required this.stagePalette});

  final StagePalette stagePalette;

  final double fraction;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final rect = Rect.fromCircle(center: center, radius: 17);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, 17, paint..color = stagePalette.skyTrack);
    final sweep = 2 * math.pi * fraction.clamp(0.0, 1.0);
    if (sweep > 0) {
      canvas.drawArc(
        rect,
        -math.pi / 2,
        sweep,
        false,
        paint..color = stagePalette.sky,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      oldDelegate.fraction != fraction ||
      oldDelegate.stagePalette != stagePalette;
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
      color: context.stagePalette.well,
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
                color: tab == value
                    ? context.stagePalette.ink
                    : context.stagePalette.clear,
                borderRadius: BorderRadius.circular(10),
              ),
              child: AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                style: TextStyle(
                  color: tab == value
                      ? context.stagePalette.band
                      : context.stagePalette.muted,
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
        color: context.stagePalette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.stagePalette.edge, width: 2),
      ),
      child: Center(
        child: StageGlyphView(
          glyph: StageGlyph.close,
          color: context.stagePalette.ink,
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
    this.note,
    this.trailing,
    this.onTap,
    this.last = false,
    this.destructive = false,
    super.key,
  });

  /// The row's words.
  final String label;

  /// A line under the words, or null.
  final String? note;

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
            : Border(
                bottom: BorderSide(
                  color: context.stagePalette.divider,
                  width: 2,
                ),
              ),
      ),
      child: Row(
        spacing: 16,
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppText(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: destructive
                        ? context.surface.rec
                        : context.stagePalette.ink,
                    fontSize: 26,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (note case final note?)
                  AppText(
                    note,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.stagePalette.muted,
                      fontSize: 20,
                    ),
                  ),
              ],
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

/// Fades a scroll view's content out at an edge that has more beyond it: the
/// far edge while more follows, the near one once it has scrolled past its
/// start. Each fade follows the scroll position and eases in and out
/// (160 ms, or at once with reduced motion).
class ScrollEdgeFade extends StatefulWidget {
  /// Creates a [ScrollEdgeFade] around [child], a scroll view along [axis].
  const new({
    required this.child,
    this.axis = Axis.horizontal,
    this.behind,
    super.key,
  });

  /// How far a fade reaches in from a side edge.
  static const double width = 64;

  /// How far a fade reaches in from the top or the bottom.
  static const double height = 40;

  /// The scroll view.
  final Widget child;

  /// The way it scrolls.
  final Axis axis;

  /// The colour behind the scroll view, where it is known
  /// ([EdgeFadeMask.behind]).
  final Color Function(Offset place)? behind;

  @override
  State<ScrollEdgeFade> createState() => _ScrollEdgeFadeState();
}

class _ScrollEdgeFadeState extends State<ScrollEdgeFade> {
  bool _start = false;
  bool _end = false;

  bool _read(ScrollMetrics metrics) {
    if (metrics.axis != widget.axis) return false;
    final start = metrics.extentBefore > 0.5;
    final end = metrics.extentAfter > 0.5;
    if (start != _start || end != _end) {
      setState(() {
        _start = start;
        _end = end;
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
          tween: Tween(end: _start ? 1 : 0),
          duration: duration,
          curve: Curves.easeOut,
          builder: (context, start, child) => TweenAnimationBuilder<double>(
            tween: Tween(end: _end ? 1 : 0),
            duration: duration,
            curve: Curves.easeOut,
            builder: (context, end, child) => EdgeFadeMask(
              start: start,
              end: end,
              axis: widget.axis,
              reach: widget.axis == Axis.horizontal
                  ? ScrollEdgeFade.width
                  : ScrollEdgeFade.height,
              behind: widget.behind,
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
