import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/common/sheet_scroll_fade.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// One row of a [showOptionsSheet].
class SheetOption {
  /// Creates a [SheetOption].
  const new({
    required this.id,
    required this.label,
    this.key,
    this.enabled = true,
    this.destructive = false,
  });

  /// The row's key; `fx_option_<id>` when null.
  final Key? key;

  /// What the sheet resolves to when this row is chosen.
  final String id;

  /// The row's label.
  final String label;

  /// Whether the row can be chosen. A disabled row is dimmed rather than
  /// hidden, so the list keeps its shape.
  final bool enabled;

  /// Whether the row deletes something: its words are red.
  final bool destructive;
}

/// Opens a list of [options] under [title], with the rows of the effects'
/// options (`FxOptions`) and Cancel; [name] is the thing the choice is about,
/// when the title does not say. Resolves to the chosen
/// [SheetOption.id], or null when it was cancelled.
Future<String?> showOptionsSheet(
  BuildContext context, {
  required String title,
  required List<SheetOption> options,
  String? name,
}) => showSystemSheet<String>(
  context,
  builder: (context) =>
      _OptionsSheet(title: title, name: name, options: options),
);

class _OptionsSheet extends StatelessWidget {
  const new({required this.title, required this.name, required this.options});

  final String title;
  final String? name;
  final List<SheetOption> options;

  /// The rows shown at once; more scroll inside the sheet.
  static const int _shown = 8;

  @override
  Widget build(BuildContext context) => SystemSheet(
    key: const Key('fx_options_sheet'),
    title: title,
    actions: [
      SystemButton(
        key: const Key('fx_options_cancel'),
        label: context.l10n.cancel,
        onPressed: () => Navigator.of(context).pop(),
      ),
    ],
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 20,
      children: [
        if (name case final name?) SheetNameRow(name),
        ConstrainedBox(
          constraints: const BoxConstraints(
            maxHeight: _shown * SheetOptionRow.height,
          ),
          child: SheetScrollFade(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, option) in options.indexed)
                    SheetOptionRow(
                      key: option.key ?? Key('fx_option_${option.id}'),
                      label: option.label,
                      destructive: option.destructive,
                      last: i == options.length - 1,
                      onTap: option.enabled
                          ? () => Navigator.of(context).pop(option.id)
                          : null,
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// A row of a sheet's list, as `FxOptions` draws it: 72 high with a rule
/// under it, its label at the left and a chevron at the right. A
/// [destructive] row is red and has no chevron.
class SheetOptionRow extends StatelessWidget {
  /// Creates a [SheetOptionRow].
  const new({
    required this.label,
    required this.onTap,
    this.destructive = false,
    this.last = false,
    super.key,
  });

  /// The row's height.
  static const double height = 72;

  /// The label's look.
  static TextStyle labelStyle(BuildContext context) => TextStyle(
    color: context.stagePalette.ink,
    fontSize: 26,
    fontWeight: FontWeight.w600,
    height: 1.2,
  );

  /// The row's words.
  final String label;

  /// Chooses it; null dims it.
  final VoidCallback? onTap;

  /// Whether it deletes something.
  final bool destructive;

  /// Whether it is the last row, with no rule under it.
  final bool last;

  @override
  Widget build(BuildContext context) => BoardTappable(
    semanticLabel: label,
    radius: 8,
    onTap: onTap,
    builder: (context, pressed) => AnimatedContainer(
      duration: boardPressEase(pressed),
      curve: Curves.easeOut,
      height: height,
      decoration: BoxDecoration(
        color: pressed
            ? context.stagePalette.rowPressed
            : context.stagePalette.clear,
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
        spacing: 18,
        children: [
          Expanded(
            child: AppText(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: destructive
                  ? labelStyle(context)
                        .copyWith(color: context.systemPalette.destructiveInk)
                  : labelStyle(context),
            ),
          ),
          if (!destructive)
            BoardGlyphView(
              glyph: BoardGlyph.chevron,
              color: context.stagePalette.faintText,
              size: 26,
              stroke: 2.6,
            ),
        ],
      ),
    ),
  );
}
