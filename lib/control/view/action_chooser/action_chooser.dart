import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/pedal_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// Opens the action chooser (CustomChooser): [title], None, a search, the
/// groups down the left and the open group's actions in two columns on the
/// right, the current one ticked. A tap outside leaves it unchanged.
///
/// Resolves to the chosen action wrapped (`null` inside for None), or
/// `null` when it was left.
Future<PedalChoiceResult<T?>?> showActionChooser<T>(
  BuildContext context, {
  required String title,
  required List<PedalChoiceGroup<T>> groups,
  required T? current,
}) {
  final reduced = MediaQuery.disableAnimationsOf(context);
  return Navigator.of(context).push(
    PageRouteBuilder<PedalChoiceResult<T?>>(
      opaque: false,
      barrierDismissible: true,
      barrierLabel: context.l10n.pedalSetupCancel,
      barrierColor: context.pedalBoardPalette.chooserScrim,
      transitionDuration: const Duration(milliseconds: 160),
      reverseTransitionDuration: const Duration(milliseconds: 120),
      pageBuilder: (context, _, _) =>
          ActionChooser<T>(title: title, groups: groups, current: current),
      transitionsBuilder: (context, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOut,
          reverseCurve: Curves.easeOut,
        );
        final faded = FadeTransition(opacity: curved, child: child);
        return reduced
            ? faded
            : ScaleTransition(
                scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
                child: faded,
              );
      },
    ),
  );
}

/// The actions' two columns of 76 px rows.
const _actionGrid = SliverGridDelegateWithFixedCrossAxisCount(
  crossAxisCount: 2,
  mainAxisSpacing: 10,
  crossAxisSpacing: 10,
  mainAxisExtent: 76,
);

/// The chooser's panel, drawn on the board's 1920 × 1080 canvas.
class ActionChooser<T> extends StatefulWidget {
  /// Creates an [ActionChooser].
  const new({
    required this.title,
    required this.groups,
    required this.current,
    super.key,
  });

  /// What is being set (`Track 2 · Bank A · Hold`).
  final String title;

  /// The catalogue's groups.
  final List<PedalChoiceGroup<T>> groups;

  /// What it does now, or null for None.
  final T? current;

  @override
  State<ActionChooser<T>> createState() => _ActionChooserState<T>();
}

class _ActionChooserState<T> extends State<ActionChooser<T>> {
  /// The open group: the one holding the current action, else the first.
  late int _group = () {
    final at = widget.groups.indexWhere(
      (g) => g.choices.any((c) => c.value == widget.current),
    );
    return at < 0 ? 0 : at;
  }();

  /// What the search finds; empty shows the open group.
  String _query = '';

  Future<void> _search() async {
    final l10n = context.l10n;
    final answer = await showConsoleRenameSheet(
      context,
      title: l10n.actionChooserSearch,
      subtitle: widget.title,
      current: _query,
      fieldLabel: l10n.actionChooserSearch,
      allowEmpty: true,
    );
    if (answer != null && mounted) setState(() => _query = answer.trim());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final query = _query.toLowerCase();
    final shown = query.isEmpty
        ? widget.groups[_group].choices
        : [
            for (final group in widget.groups)
              for (final choice in group.choices)
                if (choice.label.toLowerCase().contains(query)) choice,
          ];
    return Center(
      child: FittedBox(
        child: SizedBox(
          width: 1920,
          height: 1080,
          child: Stack(
            children: [
              Positioned(
                left: 260,
                top: 150,
                width: 1400,
                height: 880,
                child: Material(
                  key: const Key('pedal_choice_picker'),
                  type: MaterialType.transparency,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: context.stagePalette.sheet,
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(
                        color: context.stagePalette.edge,
                        width: 2,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: context.pedalBoardPalette.chooserShadow,
                          blurRadius: 80,
                          offset: const Offset(0, 24),
                        ),
                      ],
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(30),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 20,
                        children: [
                          Row(
                            spacing: 24,
                            children: [
                              Expanded(
                                child: BoardText(
                                  widget.title,
                                  key: const Key('pedal_choice_title'),
                                  size: 32,
                                  weight: FontWeight.w800,
                                ),
                              ),
                              BoardButton(
                                key: const Key('pedal_choice_none'),
                                label: l10n.actionNone,
                                anchor: AlignmentDirectional.centerEnd,
                                onTap: () =>
                                    Navigator.of(context)
                                        .pop(PedalChoiceResult<T?>(null)),
                              ),
                            ],
                          ),
                          _SearchBox(
                            query: _query,
                            onTap: () => unawaited(_search()),
                          ),
                          Expanded(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: 28,
                              children: [
                                SizedBox(
                                  width: 380,
                                  child: ListView(
                                    padding: EdgeInsets.zero,
                                    children: [
                                      for (final (i, group)
                                          in widget.groups.indexed)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            bottom: 3,
                                          ),
                                          child: _GroupRow(
                                            key: Key(
                                              'pedal_choice_group_${group.id}',
                                            ),
                                            label: group.label,
                                            selected:
                                                query.isEmpty && i == _group,
                                            onTap: () => setState(() {
                                              _group = i;
                                              _query = '';
                                            }),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                Expanded(
                                  child: shown.isEmpty
                                      ? Align(
                                          alignment: Alignment.topLeft,
                                          child: BoardText(
                                            l10n.actionChooserNoMatch(_query),
                                            key: const Key(
                                              'pedal_choice_no_match',
                                            ),
                                            size: 24,
                                            color: context.stagePalette.muted,
                                          ),
                                        )
                                      : GridView.builder(
                                          padding: EdgeInsets.zero,
                                          gridDelegate: _actionGrid,
                                          itemCount: shown.length,
                                          itemBuilder: (context, i) =>
                                              _ActionRow(
                                                key: Key(
                                                  'pedal_choice_${shown[i].id}',
                                                ),
                                                label: shown[i].label,
                                                detail: shown[i].detail,
                                                current:
                                                    shown[i].value ==
                                                    widget.current,
                                                onTap: () =>
                                                    Navigator.of(context).pop(
                                                      PedalChoiceResult<T?>(
                                                        shown[i].value,
                                                      ),
                                                    ),
                                              ),
                                        ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The search box: the query, or "Search actions", over the keyboard sheet.
class _SearchBox extends StatelessWidget {
  const new({required this.query, required this.onTap});

  final String query;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return BoardTappable(
      key: const Key('pedal_choice_search'),
      semanticLabel: l10n.actionChooserSearch,
      radius: 14,
      onTap: onTap,
      builder: (context, pressed) => AnimatedContainer(
        duration: boardPressEase(pressed),
        curve: Curves.easeOut,
        height: 72,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: pressed
              ? context.stagePalette.buttonPressed
              : context.stagePalette.detail,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: context.stagePalette.edge, width: 2),
        ),
        child: Row(
          spacing: 14,
          children: [
            Icon(LucideIcons.search, size: 28, color: context.stagePalette.dim),
            Expanded(
              child: BoardText(
                query.isEmpty ? l10n.actionChooserSearch : query,
                size: 24,
                color: query.isEmpty
                    ? context.pedalBoardPalette.faint
                    : context.stagePalette.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A group down the left: white with a bar at its edge when open.
class _GroupRow extends StatelessWidget {
  const new({
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => BoardTappable(
    semanticLabel: label,
    selected: selected,
    onTap: onTap,
    builder: (context, pressed) => AnimatedContainer(
      duration: boardPressEase(pressed),
      curve: Curves.easeOut,
      height: 56,
      // The edge bar takes 4 of the board's 20.
      padding: const EdgeInsets.symmetric(horizontal: 16),
      alignment: AlignmentDirectional.centerStart,
      decoration: BoxDecoration(
        color: selected
            ? context.pedalBoardPalette.rangeGround
            : pressed
            ? context.stagePalette.buttonPressed
            : context.pedalBoardPalette.rangeGround.withValues(alpha: 0),
        borderRadius: BorderRadius.circular(12),
        border: BorderDirectional(
          start: BorderSide(
            color: selected
                ? context.stagePalette.ink
                : context.stagePalette.ink.withValues(alpha: 0),
            width: 4,
          ),
        ),
      ),
      child: BoardText(
        label,
        size: 23,
        weight: selected ? FontWeight.w700 : FontWeight.w600,
        color: selected ? context.stagePalette.ink : context.stagePalette.muted,
      ),
    ),
  );
}

/// An action: its name, a line on what it does where the name does not say,
/// and a tick on the one the control does now.
class _ActionRow extends StatelessWidget {
  const new({
    required this.label,
    required this.detail,
    required this.current,
    required this.onTap,
    super.key,
  });

  final String label;
  final String? detail;
  final bool current;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => BoardTappable(
    semanticLabel: [label, ?detail].join(', '),
    selected: current,
    onTap: onTap,
    builder: (context, pressed) => AnimatedContainer(
      duration: boardPressEase(pressed),
      curve: Curves.easeOut,
      padding: const EdgeInsets.symmetric(horizontal: 22),
      decoration: BoxDecoration(
        color: current
            ? context.pedalBoardPalette.pedalPicked
            : pressed
            ? context.stagePalette.buttonPressed
            : context.stagePalette.buttonPressed.withValues(alpha: 0),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: current
              ? context.stagePalette.ink
              : context.stagePalette.detailEdge,
          width: current ? 3 : 2,
        ),
      ),
      child: Row(
        spacing: 16,
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                BoardText(label, size: 25, weight: FontWeight.w700),
                if (detail case final detail?)
                  BoardText(
                    detail,
                    size: 18,
                    color: context.stagePalette.muted,
                  ),
              ],
            ),
          ),
          if (current)
            SizedBox.square(
              dimension: 30,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: context.stagePalette.ink,
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: BoardGlyphView(
                    glyph: BoardGlyph.tick,
                    color: context.stagePalette.band,
                    size: 20,
                    stroke: 3,
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
