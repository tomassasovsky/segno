import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/library/view/library_glyphs.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// A cell of a Library list's grid after the name: its width and what it
/// holds.
typedef LibraryColumn<T> = (double width, T cell);

/// The left side of the Library's two sections (`Library`, `LibAudio`):
/// 1040 wide beside what is selected, ruled off on its right. The chips,
/// when there are any, then the column headings and the rows.
class LibraryListFrame extends StatelessWidget {
  /// Creates the frame.
  const new({
    required this.headings,
    required this.rows,
    this.chips,
    super.key,
  });

  /// The chips over the headings, or null for none.
  final Widget? chips;

  /// The column headings.
  final Widget headings;

  /// The rows.
  final Widget rows;

  /// The side's width on the boards.
  static const double width = 1040;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
    decoration: BoxDecoration(
      border: Border(
        right: BorderSide(color: context.stagePalette.bandRule, width: 2),
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (chips case final chips?) ...[chips, const SizedBox(height: 8)],
        headings,
        const SizedBox(height: 8),
        Expanded(child: rows),
      ],
    ),
  );
}

/// A Library list's grid: the name takes what the [columns] leave, 16
/// apart, 20 in from each end.
class LibraryListGrid extends StatelessWidget {
  /// Creates a row of the grid.
  const new({required this.name, required this.columns, super.key});

  /// The name cell.
  final Widget name;

  /// The cells after it.
  final List<LibraryColumn<Widget>> columns;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 20),
    child: Row(
      children: [
        Expanded(child: name),
        for (final (width, cell) in columns) ...[
          const SizedBox(width: 16),
          SizedBox(width: width, child: cell),
        ],
      ],
    ),
  );
}

/// A Library list's column headings, in 18/700.
class LibraryListHeadings extends StatelessWidget {
  /// Creates the headings.
  const new({required this.name, required this.columns, super.key});

  /// Over the names.
  final String name;

  /// Over the other columns.
  final List<LibraryColumn<String>> columns;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      color: context.libraryPalette.label,
      fontSize: 18,
      fontWeight: FontWeight.w700,
      height: 1.2,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: LibraryListGrid(
        name: AppText(name, style: style),
        columns: [
          for (final (width, label) in columns)
            (width, AppText(label, style: style)),
        ],
      ),
    );
  }
}

/// One 84-high row of a Library list: its [name] with a [tag] after it,
/// then the [columns]. The selected row is filled dark sky and edged in
/// sky, and eases into and out of that in 160 ms. A row that cannot be
/// chosen is dimmed, with the reason in the columns' place.
class LibraryListRow extends StatelessWidget {
  /// Creates a row.
  const new({
    required this.name,
    required this.columns,
    required this.value,
    required this.selected,
    required this.onTap,
    this.tag,
    this.refusal,
    super.key,
  });

  /// What the row is.
  final String name;

  /// The word in a chip after the name, or null for none.
  final String? tag;

  /// The cells after the name.
  final List<LibraryColumn<Widget>> columns;

  /// The rest of the row, for a screen reader.
  final String value;

  /// Whether it is the one shown beside the list.
  final bool selected;

  /// Selects it; null on one that cannot be.
  final VoidCallback? onTap;

  /// Why it cannot be chosen, or null.
  final String? refusal;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: onTap != null,
    selected: selected,
    label: name,
    value: value,
    excludeSemantics: true,
    child: LoopFocusable(
      radius: 12,
      enabled: onTap != null,
      onActivate: onTap ?? () {},
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          height: 84,
          decoration: BoxDecoration(
            color: selected
                ? context.libraryPalette.selectedFill
                : context.stagePalette.sheet,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? context.libraryPalette.selectedEdge
                  : context.stagePalette.bandRule,
              width: 2,
            ),
          ),
          child: LibraryListGrid(
            name: Row(
              children: [
                Flexible(
                  fit: refusal == null ? FlexFit.loose : FlexFit.tight,
                  child: AppText(
                    name,
                    key: const Key('library_row_name'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.stagePalette.ink.withValues(
                        alpha: refusal == null ? 1 : 0.45,
                      ),
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      height: 1.2,
                    ),
                  ),
                ),
                if (tag case final tag?) ...[
                  const SizedBox(width: 12),
                  LibraryTagChip(tag),
                ],
                if (refusal case final refusal?) ...[
                  const SizedBox(width: 16),
                  AppText(
                    refusal,
                    key: const Key('library_row_refusal'),
                    maxLines: 1,
                    style: TextStyle(
                      color: context.stagePalette.muted,
                      fontSize: 22,
                      height: 1.2,
                    ),
                  ),
                ],
              ],
            ),
            columns: refusal == null ? columns : const [],
          ),
        ),
      ),
    ),
  );
}

/// The chip after a row's name (`LOADED`, `RECOVERED`): 16/800, outlined.
class LibraryTagChip extends StatelessWidget {
  /// Creates the chip saying [text].
  const new(this.text, {super.key});

  /// Its word.
  final String text;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    key: const Key('library_row_tag'),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: context.libraryPalette.chipEdge, width: 2),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: AppText(
        text,
        style: TextStyle(
          color: context.libraryPalette.figure,
          fontSize: 16,
          fontWeight: FontWeight.w800,
          height: 1.2,
        ),
        textHeightBehavior: const TextHeightBehavior(),
      ),
    ),
  );
}

/// A figure in a row (a tempo, a track count, a length), in 24 with digits
/// of one width.
class LibraryFigure extends StatelessWidget {
  /// Creates the figure [text].
  const new(this.text, {super.key});

  /// The figure.
  final String text;

  @override
  Widget build(BuildContext context) => AppText(
    text,
    maxLines: 1,
    style: TextStyle(
      color: context.libraryPalette.figure,
      fontSize: 24,
      height: 1.2,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  );
}

/// A row's day, in 24 and muted.
class LibraryWhen extends StatelessWidget {
  /// Creates the day [text].
  const new(this.text, {super.key});

  /// The day.
  final String text;

  @override
  Widget build(BuildContext context) => AppText(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
      color: context.stagePalette.muted,
      fontSize: 24,
      height: 1.2,
    ),
  );
}

/// The line where a Library list has no rows: nothing saved yet, or no
/// match.
class LibraryListNotice extends StatelessWidget {
  /// Creates the line saying [text].
  const new(this.text, {this.textKey, super.key});

  /// What it says.
  final String text;

  /// The key of the line itself, for finding it.
  final Key? textKey;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 28, 20, 0),
    child: AppText(
      text,
      key: textKey,
      style: TextStyle(
        color: context.stagePalette.muted,
        fontSize: 22,
        height: 1.2,
      ),
    ),
  );
}

/// The header's search box, 520 x 64. The console has no keys,
/// so a tap opens the on-screen keyboard sheet; an empty answer clears the
/// search.
class LibrarySearchField extends StatelessWidget {
  /// Creates the search field showing [query], or [label] while it is empty.
  const new({
    required this.label,
    required this.query,
    required this.onSearch,
    super.key,
  });

  /// What it searches, as its placeholder and its keyboard sheet's title.
  final String label;

  /// The search now.
  final String query;

  /// Told the new search.
  final ValueChanged<String> onSearch;

  Future<void> _edit(BuildContext context) async {
    final answer = await showConsoleRenameSheet(
      context,
      title: label,
      subtitle: label,
      current: query,
      fieldLabel: label,
      allowEmpty: true,
    );
    if (answer != null) onSearch(answer.trim());
  }

  @override
  Widget build(BuildContext context) {
    final placeholder = query.isEmpty;
    return Semantics(
      textField: true,
      label: label,
      value: placeholder ? null : query,
      excludeSemantics: true,
      child: LoopFocusable(
        radius: 12,
        onActivate: () => unawaited(_edit(context)),
        child: Material(
          color: context.stagePalette.sheet,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: context.stagePalette.edge, width: 2),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            canRequestFocus: false,
            onTap: () => unawaited(_edit(context)),
            child: SizedBox(
              width: 520,
              height: 64,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  children: [
                    LibraryGlyphView(
                      glyph: LibraryGlyph.search,
                      color: context.libraryPalette.label,
                      size: 24,
                      stroke: 2.4,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: AppText(
                        placeholder ? label : query,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: placeholder
                              ? context.libraryPalette.label
                              : context.stagePalette.ink,
                          fontSize: 22,
                          height: 1,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One chip over a list: 64 high, as wide as its label, drawn like a row
/// and sky-edged when it is the one chosen (`LibAudio`).
class LibraryChip extends StatelessWidget {
  /// Creates a [LibraryChip].
  const new({
    required this.label,
    required this.selected,
    required this.onTap,
    this.onLongPress,
    super.key,
  });

  /// The height of a row of chips.
  static const double height = 64;

  /// Its words.
  final String label;

  /// Whether this chip is the one chosen.
  final bool selected;

  /// Chooses this chip.
  final VoidCallback onTap;

  /// Opens its options, when it has some.
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    label: label,
    excludeSemantics: true,
    child: LoopFocusable(
      radius: 12,
      onActivate: onTap,
      child: Material(
        color: selected
            ? context.libraryPalette.selectedFill
            : context.stagePalette.sheet,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected
                ? context.libraryPalette.selectedEdge
                : context.stagePalette.bandRule,
            width: 2,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          canRequestFocus: false,
          onTap: onTap,
          onLongPress: onLongPress,
          child: SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 26),
              child: Center(
                widthFactor: 1,
                child: AppText(
                  label,
                  style: TextStyle(
                    color: selected
                        ? context.stagePalette.ink
                        : context.libraryPalette.figure,
                    fontSize: 23,
                    fontWeight: FontWeight.w700,
                    height: 1,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
