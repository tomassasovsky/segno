import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/explain.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/sound/board/board_glyphs.dart';
import 'package:segno/looper/view/sound/board/board_touch.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// A small menu beside what opened it. It grows out of [origin] and shrinks
/// back into it.
class BoardPopover extends StatelessWidget {
  /// Creates a [BoardPopover].
  const new({
    required this.open,
    required this.origin,
    required this.child,
    this.width = 430,
    this.tip,
    super.key,
  });

  /// Whether it is open.
  final bool open;

  /// The corner or edge it grows from.
  final Alignment origin;

  /// Its width, or null for its content's.
  final double? width;

  /// The edge an arrow to what opened it stands on, and how far along that edge
  /// its middle is, or null for no arrow. With one, [child] fills the popover
  /// to its edges.
  final ({AxisDirection edge, double at})? tip;

  /// What it holds, kept while it closes.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final tip = this.tip;
    return IgnorePointer(
      ignoring: !open,
      child: ExcludeFocus(
        excluding: !open,
        child: ExcludeSemantics(
          excluding: !open,
          // From nothing the first time too, which AnimatedOpacity skips.
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: open ? 1 : 0),
            duration: still ? Duration.zero : const Duration(milliseconds: 180),
            curve: boardEase,
            builder: (context, shown, child) =>
                Opacity(opacity: shown, child: child),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0.94, end: open ? 1 : 0.94),
              duration: still
                  ? Duration.zero
                  : const Duration(milliseconds: 240),
              curve: const Cubic(0.2, 0.8, 0.3, 1),
              builder: (context, size, child) =>
                  Transform.scale(scale: size, alignment: origin, child: child),
              child: Container(
                width: width,
                padding: tip == null ? const EdgeInsets.all(12) : null,
                decoration: ShapeDecoration(
                  color: context.soundBoardPalette.popover,
                  shape: _PopoverShape(tip),
                  shadows: [
                    BoxShadow(
                      color: context.soundBoardPalette.popoverShadow,
                      blurRadius: 40,
                      offset: const Offset(0, 14),
                    ),
                  ],
                ),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A popover's outline, with its arrow.
class _PopoverShape extends ShapeBorder {
  const new(this.tip);

  final ({AxisDirection edge, double at})? tip;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  ShapeBorder scale(double t) => this;

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final tip = this.tip;
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(tip == null ? 28 : 24)),
      );
    if (tip == null) return path;
    final arrow = switch (tip.edge) {
      AxisDirection.right => [
        Offset(rect.right, rect.top + tip.at - 18),
        Offset(rect.right, rect.top + tip.at + 18),
        Offset(rect.right + 18, rect.top + tip.at),
      ],
      AxisDirection.left => [
        Offset(rect.left, rect.top + tip.at - 18),
        Offset(rect.left, rect.top + tip.at + 18),
        Offset(rect.left - 18, rect.top + tip.at),
      ],
      AxisDirection.down => [
        Offset(rect.left + tip.at - 18, rect.bottom),
        Offset(rect.left + tip.at + 18, rect.bottom),
        Offset(rect.left + tip.at, rect.bottom + 18),
      ],
      AxisDirection.up => [
        Offset(rect.left + tip.at - 18, rect.top),
        Offset(rect.left + tip.at + 18, rect.top),
        Offset(rect.left + tip.at, rect.top - 18),
      ],
    };
    return Path.combine(
      PathOperation.union,
      path,
      Path()..addPolygon(arrow, true),
    );
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}
}

/// The heading of a popover with an arrow, on the line the first of its
/// buttons starts under.
class BoardPopoverHead extends StatelessWidget {
  /// Creates a [BoardPopoverHead].
  const new(this.text, {super.key});

  /// The words.
  final String text;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 34,
    child: FitText(
      text,
      style: TextStyle(
        color: context.soundBoardPalette.muted,
        fontSize: 26,
        height: 1.2,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

/// A button of a popover with an arrow, white when it is the chosen one.
class BoardPopoverKey extends StatelessWidget {
  /// Creates a [BoardPopoverKey].
  const new({
    required this.label,
    required this.on,
    required this.onTap,
    required this.width,
    required this.height,
    this.fontSize = 28,
    this.note,
    this.semanticLabel,
    super.key,
  });

  /// Its words.
  final String label;

  /// Smaller words under them, or null.
  final String? note;

  /// What a screen reader calls it, or null for its words.
  final String? semanticLabel;

  /// Whether it is the chosen one.
  final bool on;

  /// What it does.
  final VoidCallback onTap;

  /// Its size.
  final double width;

  /// See [width].
  final double height;

  /// The size of [label].
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final palette = context.soundBoardPalette;
    final note = this.note;
    return BoardTap(
      selected: on,
      semanticLabel: semanticLabel ?? [label, ?note].join(', '),
      borderRadius: 16,
      color: on ? palette.ink : palette.popoverKey,
      pressedColor: on ? null : palette.buttonPressed,
      back: Duration.zero,
      onTap: onTap,
      child: Container(
        width: width,
        height: height,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            FitText(
              label,
              style: TextStyle(
                color: on ? palette.onInk : palette.ink,
                fontSize: fontSize,
                height: 1.2,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (note != null)
              FitText(
                note,
                style: TextStyle(
                  color: on ? palette.onInk : palette.muted,
                  fontSize: 22,
                  height: 1.2,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The small heading of a popover.
class BoardPopoverTitle extends StatelessWidget {
  /// Creates a [BoardPopoverTitle].
  const new(this.text, {this.explain, super.key});

  /// The words.
  final String text;

  /// What the setting does, behind a `?` after the words, or null for none.
  final String? explain;

  @override
  Widget build(BuildContext context) => Explained(
    title: text,
    text: explain,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(22, 14, 22, 10),
      child: ExplainMark(
        title: AppText(
          text,
          style: TextStyle(
            color: context.soundBoardPalette.muted,
            fontSize: 24,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ),
  );
}

/// One row of a popover: a picture, words, and a check when it is on.
class BoardPopoverRow extends StatelessWidget {
  /// Creates a [BoardPopoverRow].
  const new({
    required this.glyph,
    required this.label,
    required this.on,
    required this.onTap,
    this.note,
    super.key,
  });

  /// Its picture.
  final BoardGlyph glyph;

  /// Its words.
  final String label;

  /// Smaller words under them, or null.
  final String? note;

  /// Whether it is on.
  final bool on;

  /// What it does, or null when it cannot change now.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ink = onTap == null
        ? context.soundBoardPalette.faint
        : context.soundBoardPalette.ink;
    final note = this.note;
    return BoardTap(
      selected: on,
      semanticLabel: [label, ?note].join(', '),
      borderRadius: 18,
      pressedColor: context.soundBoardPalette.rim,
      back: Duration.zero,
      onTap: onTap,
      child: SizedBox(
        height: 84,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 22),
          child: Row(
            spacing: 20,
            children: [
              BoardGlyphView(glyph: glyph, color: ink, size: 40),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FitText(
                      label,
                      style: TextStyle(
                        color: ink,
                        fontSize: 28,
                        height: note == null ? null : 1.15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (note != null)
                      FitText(
                        note,
                        style: TextStyle(
                          color: context.soundBoardPalette.muted,
                          fontSize: 24,
                          height: 1.15,
                        ),
                      ),
                  ],
                ),
              ),
              AnimatedOpacity(
                opacity: on ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                curve: boardEase,
                child: BoardGlyphView(
                  glyph: BoardGlyph.check,
                  color: ink,
                  size: 40,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The outputs something can play through and, for an input, when it is
/// heard.
class BoardOutputsMenu extends StatelessWidget {
  /// Creates a [BoardOutputsMenu].
  const new({
    required this.outputs,
    required this.onOutput,
    this.heard,
    this.onHeard,
    super.key,
  });

  /// Each output, by number and name, with its picture, whether it plays and
  /// whether the interface has it.
  final List<({int bus, String name, BoardGlyph glyph, bool on, bool here})>
  outputs;

  /// Told which was tapped.
  final ValueChanged<int> onOutput;

  /// When the input is heard live, or null for what is not one.
  final MonitorMode? heard;

  /// Told when it should be heard.
  final ValueChanged<MonitorMode>? onHeard;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final heard = this.heard;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 504),
          child: ScrollEdgeFade(
            axis: Axis.vertical,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (outputs.isEmpty)
                    BoardPopoverTitle(l10n.routingNoDestinationsYet),
                  for (final each in outputs)
                    BoardPopoverRow(
                      key: Key('board_output_${each.bus}'),
                      glyph: each.glyph,
                      label: each.name,
                      note: each.here ? null : l10n.boardNotOnInterface,
                      on: each.on,
                      onTap: () => onOutput(each.bus),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (heard != null) ...[
          BoardPopoverTitle(l10n.soundHearLive, explain: l10n.explainHearLive),
          BoardPicks<MonitorMode>(
            choices: [
              (value: MonitorMode.off, label: l10n.soundHearNever, flex: 4),
              (
                value: MonitorMode.auto,
                label: l10n.soundHearRecording,
                flex: 5,
              ),
              (value: MonitorMode.on, label: l10n.soundHearAlways, flex: 4),
            ],
            chosen: heard,
            onPick: (mode) => onHeard?.call(mode),
          ),
        ],
      ],
    );
  }
}

/// A few choices side by side in a popover, one of them chosen.
class BoardPicks<T extends Object> extends StatelessWidget {
  /// Creates a [BoardPicks].
  const new({
    required this.choices,
    required this.chosen,
    required this.onPick,
    super.key,
  });

  /// Each choice, its words and its share of the width.
  final List<({T value, String label, int flex})> choices;

  /// The one chosen.
  final T chosen;

  /// Told which was tapped.
  final ValueChanged<T> onPick;

  @override
  Widget build(BuildContext context) => Row(
    spacing: 8,
    children: [
      for (final (:value, :label, :flex) in choices)
        Expanded(
          flex: flex,
          child: _Pick(
            key: ValueKey(value),
            label: label,
            on: chosen == value,
            lines: 2,
            onTap: () => onPick(value),
          ),
        ),
    ],
  );
}

/// The positions of a control that is a choice.
class BoardChoiceMenu extends StatelessWidget {
  /// Creates a [BoardChoiceMenu].
  const new({
    required this.title,
    required this.choices,
    required this.position,
    required this.onPick,
    super.key,
  });

  /// The control's name.
  final String title;

  /// Its positions, by name.
  final List<String> choices;

  /// The one it is at.
  final int position;

  /// Told which was picked.
  final ValueChanged<int> onPick;

  @override
  Widget build(BuildContext context) {
    final columns = choices.length > 9 ? 4 : choices.length.clamp(1, 3);
    return IntrinsicWidth(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BoardPopoverTitle(title),
          for (var row = 0; row * columns < choices.length; row++)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: Row(
                spacing: 10,
                children: [
                  for (var i = row * columns; i < row * columns + columns; i++)
                    Expanded(
                      child: i >= choices.length
                          ? const SizedBox.shrink()
                          : _Pick(
                              key: Key('board_choice_$i'),
                              label: choices[i],
                              on: i == position,
                              onTap: () => onPick(i),
                            ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Pick extends StatelessWidget {
  const new({
    required this.label,
    required this.on,
    required this.onTap,
    this.lines = 1,
    super.key,
  });

  final String label;
  final bool on;
  final int lines;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => BoardTap(
    selected: on,
    semanticLabel: label,
    borderRadius: 18,
    color: on
        ? context.soundBoardPalette.ink
        : context.soundBoardPalette.button,
    pressedColor: on ? null : context.soundBoardPalette.buttonPressed,
    back: Duration.zero,
    onTap: onTap,
    child: Container(
      height: 88,
      constraints: BoxConstraints(minWidth: lines == 1 ? 170 : 0),
      padding: EdgeInsets.symmetric(horizontal: lines == 1 ? 20 : 8),
      alignment: Alignment.center,
      child: AppText(
        label,
        maxLines: lines,
        textAlign: TextAlign.center,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: on
              ? context.soundBoardPalette.onInk
              : context.soundBoardPalette.ink,
          fontSize: lines == 1 ? 28 : 24,
          height: 1.15,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}
