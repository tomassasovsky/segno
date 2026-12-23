import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/theme/theme.dart';

/// The pieces the Sound view and the edit panel share (SEG-233, `Sound`,
/// `PanelFx`, `FxAddRack`): a dashed Add cell, the white check, a segmented
/// choice in its well, a level bar and an effect's thumbnail.

/// A rounded rectangle outlined in dashes, as the boards draw an Add cell.
class DashedOutline extends StatelessWidget {
  /// Creates a [DashedOutline].
  const new({
    required this.child,
    this.color,
    this.radius = 8,
    this.width = 2,
    super.key,
  });

  /// What sits inside.
  final Widget child;

  /// The dashes' colour, or null for the usual one.
  final Color? color;

  /// The corner radius.
  final double radius;

  /// The stroke width.
  final double width;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _DashPainter(
      color: color ?? context.stagePalette.dashed,
      radius: radius,
      width: width,
    ),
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
      color: context.stagePalette.well,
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
                color: option == value
                    ? context.stagePalette.ink
                    : context.stagePalette.clear,
                borderRadius: BorderRadius.circular(8),
              ),
              child: AppText(
                word,
                maxLines: 1,
                style: TextStyle(
                  color: option == value
                      ? context.stagePalette.band
                      : context.stagePalette.dim,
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
