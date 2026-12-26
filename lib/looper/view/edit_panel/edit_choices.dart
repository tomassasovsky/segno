import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:segno/common/explain.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/theme/theme.dart';

/// One cell of an [EditChoiceGrid]: a word that is on or off.
@immutable
class EditChoice {
  /// Creates an [EditChoice].
  const new({
    required this.id,
    required this.label,
    required this.on,
    required this.onTap,
  });

  /// Tells the cell apart from the others of its grid.
  final Object id;

  /// The cell's words.
  final String label;

  /// Whether it is on: white with a tick.
  final bool on;

  /// Switches it, or null while it cannot change.
  final VoidCallback? onTap;
}

/// A titled group of choices in the Mix and routing tab (SEG-240): the title
/// with a quiet line beside it, then the cells.
class EditChoiceSection extends StatelessWidget {
  /// Creates an [EditChoiceSection].
  const new({
    required this.title,
    required this.choices,
    required this.columns,
    this.explain,
    this.onExplain,
    this.hint,
    this.rows = 1,
    super.key,
  });

  /// What the choices decide.
  final String title;

  /// What the setting does, behind a `?` after the title, or null for none.
  final String? explain;

  /// Told when the bubble behind the `?` opens and when it closes.
  final ValueChanged<bool>? onExplain;

  /// How to choose, or why nothing can be chosen now.
  final String? hint;

  /// The cells, in order.
  final List<EditChoice> choices;

  /// How many cells the board draws across.
  final int columns;

  /// The most rows there is room for.
  final int rows;

  @override
  Widget build(BuildContext context) => Explained(
    title: title,
    text: explain,
    onOpen: onExplain,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        SizedBox(
          height: 29,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            spacing: 14,
            children: [
              ExplainMark(
                title: AppText(
                  title,
                  maxLines: 1,
                  style: TextStyle(
                    color: context.stagePalette.ink,
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (hint case final hint?)
                Flexible(
                  child: AppText(
                    hint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.stagePalette.muted,
                      fontSize: 20,
                    ),
                  ),
                ),
            ],
          ),
        ),
        EditChoiceGrid(choices: choices, columns: columns, rows: rows),
      ],
    ),
  );
}

/// Cells of one width, [columns] across.
///
/// With more than fit it first puts more across, then takes up to [rows]
/// rows, and past that scrolls sideways with a soft edge.
class EditChoiceGrid extends StatelessWidget {
  /// Creates an [EditChoiceGrid].
  const new({
    required this.choices,
    required this.columns,
    required this.rows,
    this.controller,
    super.key,
  });

  /// The cells, in order.
  final List<EditChoice> choices;

  /// How many go across at least.
  final int columns;

  /// The most rows.
  final int rows;

  /// Scrolls the cells when they do not all fit.
  final ScrollController? controller;

  /// A cell's height.
  static const double cellHeight = 76;

  /// The gap between cells.
  static const double gap = 10;

  /// The least width a cell's word and tick take.
  static const double leastWidth = 190;

  /// How many go across and down in [width].
  ({int across, int down}) _fit(double width) {
    for (var down = 1; down <= rows; down++) {
      final across = math.max(columns, (choices.length / down).ceil());
      if ((width - (across - 1) * gap) / across >= leastWidth) {
        return (across: across, down: down);
      }
    }
    return (
      across: math.max(columns, (choices.length / rows).ceil()),
      down: rows,
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final room = constraints.maxWidth;
      final (:across, :down) = _fit(room);
      final width = math.max((room - (across - 1) * gap) / across, leastWidth);
      final height = down * (cellHeight + gap) - gap;
      return SizedBox(
        height: height,
        child: ScrollEdgeFade(
          child: SingleChildScrollView(
            controller: controller,
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: across * (width + gap) - gap,
              height: height,
              child: Stack(
                children: [
                  for (final (i, choice) in choices.indexed)
                    Positioned(
                      key: ValueKey(('edit_choice', choice.id)),
                      left: (i % across) * (width + gap),
                      top: (i ~/ across) * (cellHeight + gap),
                      width: width,
                      height: cellHeight,
                      child: _ChoiceCell(choice: choice),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// One cell: white with a tick when on, outlined when off. The tick's room
/// is always kept, so a word never moves or meets it.
class _ChoiceCell extends StatelessWidget {
  const new({required this.choice});

  final EditChoice choice;

  @override
  Widget build(BuildContext context) {
    final on = choice.on;
    const change = Duration(milliseconds: 120);
    return Opacity(
      opacity: choice.onTap == null ? 0.45 : 1,
      child: StageTap(
        semanticLabel: choice.label,
        selected: on,
        borderRadius: 12,
        onTap: choice.onTap,
        child: AnimatedContainer(
          duration: change,
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: on ? context.stagePalette.ink : context.stagePalette.clear,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: on
                  ? context.stagePalette.ink
                  : context.stagePalette.sheetEdge,
              width: 2,
            ),
          ),
          child: Row(
            spacing: 10,
            children: [
              Expanded(
                child: FitText(
                  choice.label,
                  style: TextStyle(
                    color: on
                        ? context.stagePalette.band
                        : context.stagePalette.soft,
                    fontSize: 23,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              AnimatedOpacity(
                duration: change,
                curve: Curves.easeOut,
                opacity: on ? 1 : 0,
                child: StageGlyphView(
                  glyph: StageGlyph.tick,
                  color: context.stagePalette.band,
                  size: 24,
                  stroke: 3,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
