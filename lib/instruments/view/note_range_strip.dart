import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/theme.dart';

/// The 128 MIDI notes as a strip of [cells], the ones from [low] to [high]
/// lit sky: 52 cells on Played by (`InstrControls`), 54 in the MIDI input
/// popup (`InstrMidiInput`).
class NoteRangeStrip extends StatelessWidget {
  /// Creates a [NoteRangeStrip].
  const new({
    required this.low,
    required this.high,
    this.cells = 52,
    this.gap = 2,
    this.height = 56,
    this.off,
    super.key,
  });

  /// The lowest note in the range.
  final int low;

  /// The highest note in the range.
  final int high;

  /// How many cells the notes are drawn in.
  final int cells;

  /// The gap between cells.
  final double gap;

  /// The strip's height.
  final double height;

  /// A cell outside the range, or null for the usual one.
  final Color? off;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: Row(
      spacing: gap,
      children: [
        for (var i = 0; i < cells; i++)
          Expanded(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: (i + 1) * 128 / cells > low && i * 128 / cells <= high
                    ? context.stagePalette.accent
                    : off ?? context.stagePalette.rangeOff,
                borderRadius: BorderRadius.circular(3),
              ),
              child: const SizedBox.expand(),
            ),
          ),
      ],
    ),
  );
}
