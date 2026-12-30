import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// [child], a loop's area, with `REV` in its top left corner while the track
/// is [reversed] (SEG-143): over the meter or the wave, beside the ring.
class ReverseMarked extends StatelessWidget {
  /// Creates a [ReverseMarked].
  const new({required this.reversed, required this.child, super.key});

  /// Whether the track plays in reverse.
  final bool reversed;

  /// The loop's area.
  final Widget child;

  /// The mark's inset from the corner.
  static const double inset = 12;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      child,
      if (reversed)
        const PositionedDirectional(
          start: inset,
          top: inset,
          child: ReverseMark(),
        ),
    ],
  );
}

/// `REV`: the track plays in reverse. It is not a button; the column's tile
/// says it to a screen reader.
class ReverseMark extends StatelessWidget {
  /// Creates a [ReverseMark].
  const new({super.key});

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        // Dark enough to read over a lit meter or a loud wave.
        color: context.stagePalette.cueCard,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: context.stagePalette.chipEdge, width: 2),
      ),
      child: AppText(
        context.l10n.stageReverseMarker,
        maxLines: 1,
        softWrap: false,
        style: TextStyle(
          fontFamily: SurfaceTheme.displayFont,
          color: context.stagePalette.ink,
          fontSize: 20,
          fontWeight: FontWeight.w800,
          height: 1,
        ),
      ),
    ),
  );
}
