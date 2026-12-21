import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/theme/theme.dart';

/// The pieces the Sound view and the edit panel share (SEG-233, `Sound`,
/// `PanelFx`, `FxAddRack`): a dashed Add cell, the white check, a segmented
/// choice in its well, a level bar and an effect's thumbnail.

/// A rounded rectangle outlined in dashes, as the boards draw an Add cell.
class DashedOutline extends StatelessWidget {
  /// Creates a [DashedOutline].
  const new({
    required this.child,
    this.color = StagePalette.dashed,
    this.radius = 8,
    this.width = 2,
    super.key,
  });

  /// What sits inside.
  final Widget child;

  /// The dashes' colour.
  final Color color;

  /// The corner radius.
  final double radius;

  /// The stroke width.
  final double width;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _DashPainter(color: color, radius: radius, width: width),
    child: child,
  );
}

class _DashPainter extends CustomPainter {
  const new({required this.color, required this.radius, required this.width});

  final Color color;
  final double radius;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    final inset = width / 2;
    final outline = Path()
      ..addRRect(
        RRect.fromLTRBR(
          inset,
          inset,
          size.width - inset,
          size.height - inset,
          Radius.circular(radius - inset),
        ),
      );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    // A browser's dashed border: dashes three strokes long, as long apart.
    final dash = width * 3;
    for (final metric in outline.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += dash * 2) {
        canvas.drawPath(metric.extractPath(d, d + dash), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.radius != radius ||
      oldDelegate.width != width;
}

/// The dashed `+` cell that adds an effect: 38 × 44 in a row of
/// thumbnails.
class FxAddCell extends StatelessWidget {
  /// Creates an [FxAddCell].
  const new({required this.label, required this.onTap, super.key});

  /// What a screen reader says.
  final String label;

  /// Opens the add sheet.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => StageTap(
    semanticLabel: label,
    borderRadius: 8,
    onTap: onTap,
    child: const SizedBox(
      width: 38,
      height: 44,
      child: DashedOutline(
        child: Center(
          child: AppText(
            '+',
            style: TextStyle(
              color: StagePalette.dim,
              fontSize: 22,
              fontWeight: FontWeight.w700,
              height: 1,
            ),
          ),
        ),
      ),
    ),
  );
}

/// The 46 × 46 white check, or its empty outline.
class StageCheck extends StatelessWidget {
  /// Creates a [StageCheck].
  const new({
    required this.on,
    required this.label,
    required this.onTap,
    super.key,
  });

  /// Whether it is ticked.
  final bool on;

  /// What a screen reader says.
  final String label;

  /// Toggles it, or null when it cannot change.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    checked: on,
    child: StageTap(
      semanticLabel: label,
      selected: on,
      borderRadius: 10,
      onTap: onTap,
      child: Opacity(
        opacity: onTap == null ? 0.4 : 1,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            color: on ? StagePalette.ink : StagePalette.clear,
            borderRadius: BorderRadius.circular(10),
            border: on ? null : Border.all(color: StagePalette.edge, width: 2),
          ),
          child: on
              ? const Center(
                  child: StageGlyphView(
                    glyph: StageGlyph.check,
                    color: StagePalette.band,
                    size: 26,
                    stroke: 3,
                  ),
                )
              : null,
        ),
      ),
    ),
  );
}

/// A segmented choice: its options in a dark well, the chosen one white.
class StageSegmented<T> extends StatelessWidget {
  /// Creates a [StageSegmented].
  const new({
    required this.options,
    required this.value,
    required this.onChanged,
    this.height = 42,
    this.fontSize = 19,
    this.padding = 12,
    this.minWidth = 0,
    super.key,
  });

  /// Each option and its word.
  final List<(T, String)> options;

  /// The chosen option.
  final T value;

  /// Chooses an option, or null when none can be chosen.
  final ValueChanged<T>? onChanged;

  /// Each segment's height.
  final double height;

  /// The words' size.
  final double fontSize;

  /// Each segment's side padding.
  final double padding;

  /// Each segment's least width.
  final double minWidth;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      color: StagePalette.well,
      borderRadius: BorderRadius.circular(11),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 2,
      children: [
        for (final (option, word) in options)
          StageTap(
            key: ValueKey(option),
            semanticLabel: word,
            selected: option == value,
            borderRadius: 8,
            onTap: onChanged == null ? null : () => onChanged!(option),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOut,
              height: height,
              constraints: BoxConstraints(minWidth: minWidth),
              padding: EdgeInsets.symmetric(horizontal: padding),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: option == value ? StagePalette.ink : StagePalette.clear,
                borderRadius: BorderRadius.circular(8),
              ),
              child: AppText(
                word,
                maxLines: 1,
                style: TextStyle(
                  color: option == value ? StagePalette.band : StagePalette.dim,
                  fontSize: fontSize,
                  fontWeight: FontWeight.w800,
                  height: 1,
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

/// A source's level: an 8 px bar, green into amber, filled to [fill].
class SoundLevelBar extends StatelessWidget {
  /// Creates a [SoundLevelBar].
  const new({required this.fill, super.key});

  /// How much of the bar is lit, `0..1`.
  final double fill;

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
            widthFactor: fill.clamp(0.0, 1.0),
            heightFactor: 1,
            child: const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    StagePalette.greenLow,
                    StagePalette.green,
                    StagePalette.amber,
                  ],
                  stops: [0, 0.8, 1],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// One effect group as a 44 px chip with its name; dimmed while it is off.
class FxGroupChip extends StatelessWidget {
  /// Creates an [FxGroupChip].
  const new({required this.name, required this.audible, super.key});

  /// The group's name.
  final String name;

  /// Whether the group is on.
  final bool audible;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: audible ? 1 : 0.35,
    child: Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: StagePalette.dashed, width: 2),
      ),
      child: AppText(
        name,
        maxLines: 1,
        style: const TextStyle(
          color: StagePalette.soft,
          fontSize: 18,
          fontWeight: FontWeight.w800,
          height: 1,
        ),
      ),
    ),
  );
}
