import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// How long a pressed control takes to show or drop its pressed look: at
/// once on touch-down, easing back over 150 ms when the finger lifts
/// (owner, SEG-227: iOS-like touch feedback, no ink ripple).
Duration boardPressEase(bool pressed) =>
    pressed ? Duration.zero : const Duration(milliseconds: 150);

/// The parts the redesign's Setup-style pages share (SEG-238: the
/// Instruments page, Choose a sound, Played by), drawn as the boards'
/// page helpers draw them: a 112 px header, rounded blocks, 64 px buttons,
/// option tiles with a tick, link rows with a chevron, and 56 px sliders.

/// The glyphs those pages draw, from the boards' 24-unit SVG paths with
/// round caps and joins.
enum BoardGlyph {
  /// `M6 6l12 12M18 6L6 18`.
  close,

  /// `M15 5l-7 7 7 7`.
  back,

  /// `M9 5l7 7-7 7`.
  chevron,

  /// `M12 5v14M5 12h14`.
  plus,

  /// `M5 12h14`.
  minus,

  /// `M5 12l5 5 9-10`.
  tick,

  /// A waveform: `M2 12h3l2-6 3 12 3-9 2 6 2-3h5`.
  wave,

  /// Four squares: `M4 4h6v6H4z` and its three neighbours.
  grid,

  /// A speaker with two waves.
  speaker,
}

/// Draws a [BoardGlyph] scaled to its box.
class BoardGlyphPainter extends CustomPainter {
  /// Creates a [BoardGlyphPainter].
  const new({required this.glyph, required this.color, required this.stroke});

  /// Which glyph.
  final BoardGlyph glyph;

  /// The stroke colour.
  final Color color;

  /// The stroke width in the 24-unit box.
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    Path poly(List<double> xy) {
      final path = Path()..moveTo(xy[0], xy[1]);
      for (var i = 2; i < xy.length; i += 2) {
        path.lineTo(xy[i], xy[i + 1]);
      }
      return path;
    }

    switch (glyph) {
      case BoardGlyph.close:
        canvas
          ..drawPath(poly([6, 6, 18, 18]), paint)
          ..drawPath(poly([18, 6, 6, 18]), paint);
      case BoardGlyph.back:
        canvas.drawPath(poly([15, 5, 8, 12, 15, 19]), paint);
      case BoardGlyph.chevron:
        canvas.drawPath(poly([9, 5, 16, 12, 9, 19]), paint);
      case BoardGlyph.plus:
        canvas
          ..drawPath(poly([12, 5, 12, 19]), paint)
          ..drawPath(poly([5, 12, 19, 12]), paint);
      case BoardGlyph.minus:
        canvas.drawPath(poly([5, 12, 19, 12]), paint);
      case BoardGlyph.tick:
        canvas.drawPath(poly([5, 12, 10, 17, 19, 7]), paint);
      case BoardGlyph.wave:
        canvas.drawPath(
          poly([2, 12, 5, 12, 7, 6, 10, 18, 13, 9, 15, 15, 17, 12, 22, 12]),
          paint,
        );
      case BoardGlyph.grid:
        for (final (x, y) in const [(4.0, 4.0), (14.0, 4.0), (4.0, 14.0)]) {
          canvas.drawRect(Rect.fromLTWH(x, y, 6, 6), paint);
        }
        canvas.drawRect(const Rect.fromLTWH(14, 14, 6, 6), paint);
      case BoardGlyph.speaker:
        canvas
          ..drawPath(
            poly([11, 5, 6, 9, 3, 9, 3, 15, 6, 15, 11, 19])..close(),
            paint,
          )
          ..drawArc(
            Rect.fromCircle(center: const Offset(12, 12), radius: 5),
            -0.785,
            1.571,
            false,
            paint,
          )
          ..drawArc(
            Rect.fromCircle(center: const Offset(12, 12), radius: 9),
            -0.785,
            1.571,
            false,
            paint,
          );
    }
  }

  @override
  bool shouldRepaint(BoardGlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph ||
      oldDelegate.color != color ||
      oldDelegate.stroke != stroke;
}

/// A [BoardGlyph] in a [size] square.
class BoardGlyphView extends StatelessWidget {
  /// Creates a [BoardGlyphView].
  const new({
    required this.glyph,
    required this.color,
    this.size = 24,
    this.stroke = 2.4,
    super.key,
  });

  /// Which glyph.
  final BoardGlyph glyph;

  /// The stroke colour.
  final Color color;

  /// The box's side.
  final double size;

  /// The stroke width in the 24-unit box.
  final double stroke;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(
      painter: BoardGlyphPainter(glyph: glyph, color: color, stroke: stroke),
    ),
  );
}

/// Board text: Inter in [StagePalette.ink] unless told otherwise, on one
/// line with an ellipsis unless [maxLines] says more.
class BoardText extends StatelessWidget {
  /// Creates a [BoardText].
  const new(
    this.text, {
    required this.size,
    this.weight = FontWeight.w400,
    this.color,
    this.maxLines = 1,
    this.height,
    this.align,
    this.tabular = false,
    this.spacing,
    super.key,
  });

  /// The words.
  final String text;

  /// The font size.
  final double size;

  /// The weight.
  final FontWeight weight;

  /// The colour, or null for the usual one.
  final Color? color;

  /// How many lines it may take.
  final int maxLines;

  /// The line height, as a multiple of [size].
  final double? height;

  /// The alignment.
  final TextAlign? align;

  /// Whether figures are tabular.
  final bool tabular;

  /// The letter spacing.
  final double? spacing;

  @override
  Widget build(BuildContext context) => AppText(
    text,
    maxLines: maxLines,
    overflow: TextOverflow.ellipsis,
    textAlign: align,
    style: TextStyle(
      color: color ?? context.stagePalette.ink,
      fontSize: size,
      fontWeight: weight,
      height: height,
      letterSpacing: spacing ?? 0,
      fontFeatures: tabular ? const [FontFeature.tabularFigures()] : null,
    ),
  );
}

/// A focus stop that looks pressed while held: its [builder] gets whether
/// it is pressed and whether it holds the encoder's focus.
class BoardTappable extends StatefulWidget {
  /// Creates a [BoardTappable].
  const new({
    required this.onTap,
    required this.builder,
    required this.semanticLabel,
    this.radius = 12,
    this.selected,
    this.autofocus = false,
    super.key,
  });

  /// The action, or null when it is off.
  final VoidCallback? onTap;

  /// Draws the control.
  final Widget Function(BuildContext context, bool pressed) builder;

  /// The accessible name.
  final String semanticLabel;

  /// The focus ring's radius.
  final double radius;

  /// Whether it reads as selected, or null for a plain button.
  final bool? selected;

  /// Whether it takes focus when its page opens.
  final bool autofocus;

  @override
  State<BoardTappable> createState() => _BoardTappableState();
}

class _BoardTappableState extends State<BoardTappable> {
  bool _pressed = false;

  void _press(bool pressed) {
    if (_pressed != pressed) setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) {
    final onTap = widget.onTap;
    return Semantics(
      button: true,
      enabled: onTap != null,
      selected: widget.selected,
      label: widget.semanticLabel,
      excludeSemantics: true,
      child: LoopFocusable(
        enabled: onTap != null,
        autofocus: widget.autofocus,
        radius: widget.radius,
        onActivate: onTap ?? () {},
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: onTap == null ? null : (_) => _press(true),
          onTapUp: onTap == null ? null : (_) => _press(false),
          onTapCancel: () => _press(false),
          onTap: onTap,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            opacity: onTap == null ? 0.45 : 1,
            child: widget.builder(context, _pressed),
          ),
        ),
      ),
    );
  }
}

/// The page header (the boards' 112 px band): a 64 px back or close
/// button, the [title] (36/800) with an optional [subtitle] under it, the
/// [middle] after the title, and the [trailing] buttons at the end.
class BoardHeader extends StatelessWidget {
  /// Creates a [BoardHeader].
  const new({
    required this.title,
    required this.onLeading,
    required this.leadingLabel,
    this.leading = BoardGlyph.back,
    this.subtitle,
    this.middle,
    this.trailing = const [],
    super.key,
  });

  /// The header's height, its rule included.
  static const double height = 112;

  /// The title.
  final String title;

  /// The line under the title.
  final String? subtitle;

  /// Back or close.
  final BoardGlyph leading;

  /// What the leading button does.
  final VoidCallback onLeading;

  /// The leading button's accessible name.
  final String leadingLabel;

  /// What follows the title: the Instruments page's strip.
  final Widget? middle;

  /// The buttons at the end.
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) => Container(
    height: height,
    padding: const EdgeInsets.symmetric(horizontal: 24),
    decoration: BoxDecoration(
      color: context.stagePalette.band,
      border: Border(
        bottom: BorderSide(color: context.stagePalette.bandRule, width: 2),
      ),
    ),
    child: Row(
      children: [
        Transform.translate(
          offset: const Offset(-12, 0),
          child: BoardTappable(
            key: const Key('board_header_leading'),
            semanticLabel: leadingLabel,
            onTap: onLeading,
            builder: (context, pressed) => AnimatedContainer(
              duration: boardPressEase(pressed),
              curve: Curves.easeOut,
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: pressed
                    ? context.stagePalette.buttonPressed
                    : context.stagePalette.buttonPressed.withValues(alpha: 0),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Center(
                child: BoardGlyphView(
                  glyph: leading,
                  color: context.stagePalette.ink,
                  size: 32,
                  stroke: 2.6,
                ),
              ),
            ),
          ),
        ),
        // The button's -12 px margin closes the gap before the title.
        // Without a middle the title takes the row, so the trailing
        // buttons sit at its right end.
        Flexible(
          flex: middle == null ? 1 : 0,
          fit: middle == null ? FlexFit.tight : FlexFit.loose,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              BoardText(
                title,
                key: const Key('board_header_title'),
                size: 36,
                weight: FontWeight.w800,
                height: subtitle == null ? null : 1.1,
              ),
              if (subtitle case final subtitle?) ...[
                const SizedBox(height: 2),
                BoardText(
                  subtitle,
                  size: 20,
                  color: context.stagePalette.muted,
                ),
              ],
            ],
          ),
        ),
        if (middle case final middle?) ...[
          const SizedBox(width: 12 + 24),
          Expanded(child: middle),
        ],
        for (final button in trailing) ...[const SizedBox(width: 16), button],
      ],
    ),
  );
}

/// A rounded block of a page (the boards' `block`): its title (26/700)
/// with an optional [help] line under it and [headRight] beside them,
/// then [child]. A [focus]ed block is ringed in sky.
class BoardBlock extends StatelessWidget {
  /// Creates a [BoardBlock].
  const new({
    required this.title,
    required this.child,
    this.help,
    this.focus = false,
    this.headRight,
    this.gap = 14,
    super.key,
  });

  /// The block's title.
  final String title;

  /// The line under the title.
  final String? help;

  /// Whether the block is ringed in sky.
  final bool focus;

  /// What sits at the right of the title.
  final Widget? headRight;

  /// The gap under the head.
  final double gap;

  /// The block's content.
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: context.stagePalette.block,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(
        color: focus
            ? context.stagePalette.accent
            : context.stagePalette.bandRule,
        width: focus ? 3 : 2,
      ),
      boxShadow: focus
          ? [BoxShadow(color: context.stagePalette.focusGlow, spreadRadius: 3)]
          : null,
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
      // A block in a column that sizes to its content (Played by over
      // Records into track) is as tall as its content; one given a height
      // (Sound) lets its content take the rest of it.
      child: LayoutBuilder(
        builder: (context, constraints) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      BoardText(title, size: 26, weight: FontWeight.w700),
                      if (help case final help?) ...[
                        const SizedBox(height: 4),
                        BoardText(
                          help,
                          size: 19,
                          color: context.stagePalette.muted,
                          height: 1.3,
                          maxLines: 3,
                        ),
                      ],
                    ],
                  ),
                ),
                if (headRight case final headRight?) ...[
                  const SizedBox(width: 12),
                  headRight,
                ],
              ],
            ),
            SizedBox(height: gap),
            if (constraints.hasBoundedHeight) Flexible(child: child) else child,
          ],
        ),
      ),
    ),
  );
}

/// A 64 px button: [primary] is filled white, otherwise outlined.
class BoardButton extends StatelessWidget {
  /// Creates a [BoardButton].
  const new({
    required this.label,
    required this.onTap,
    this.primary = false,
    this.glyph,
    this.dashed = false,
    this.anchor = AlignmentDirectional.centerStart,
    this.height = 64,
    this.ink,
    this.autofocus = false,
    super.key,
  });

  /// The words' colour, unless it is the button's own (Remove's red).
  final Color? ink;

  /// Whether it takes focus when it appears (the encoder lands on it).
  final bool autofocus;

  /// Its height: 64, or 52 inside a strip (InstrMain's Modulate).
  final double height;

  /// The words.
  final String label;

  /// The side the button sits against: a new label's width grows or
  /// shrinks away from it.
  final AlignmentDirectional anchor;

  /// The action, or null when it is off.
  final VoidCallback? onTap;

  /// Whether it is the page's main action.
  final bool primary;

  /// A glyph before the label.
  final BoardGlyph? glyph;

  /// Whether its outline is dashed (Add instrument).
  final bool dashed;

  @override
  Widget build(BuildContext context) => BoardTappable(
    semanticLabel: label,
    autofocus: autofocus,
    onTap: onTap,
    builder: (context, pressed) {
      final ink =
          this.ink ??
          (primary
              ? context.stagePalette.band
              : dashed
              ? context.stagePalette.muted
              : context.stagePalette.buttonInk);
      final face = AnimatedContainer(
        // The pressed look shows at once; every other change, a release
        // included, eases.
        duration: pressed ? Duration.zero : const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        height: height,
        // A changing label that is wider than the button for a moment stays
        // inside it.
        clipBehavior: Clip.antiAlias,
        padding: EdgeInsets.symmetric(horizontal: primary ? 26 : 24),
        decoration: BoxDecoration(
          color: primary
              ? (pressed
                    ? context.stagePalette.buttonInk
                    : context.stagePalette.ink)
              : pressed
              ? context.stagePalette.buttonPressed
              : null,
          borderRadius: BorderRadius.circular(12),
          border: primary || dashed
              ? null
              : Border.all(
                  color: pressed
                      ? context.stagePalette.edgePressed
                      : context.stagePalette.edge,
                  width: 2,
                ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (glyph case final glyph?) ...[
              BoardGlyphView(glyph: glyph, color: ink),
              const SizedBox(width: 10),
            ],
            BoardMorphLabel(
              label: label,
              anchor: anchor,
              size: 23,
              weight: primary ? FontWeight.w800 : FontWeight.w700,
              color: ink,
            ),
          ],
        ),
      );
      return dashed
          ? CustomPaint(
              painter: _DashedEdge(stagePalette: context.stagePalette),
              child: face,
            )
          : face;
    },
  );
}

/// The 2 px dashed outline of an add button, radius 12.
class _DashedEdge extends CustomPainter {
  const new({required this.stagePalette});

  final StagePalette stagePalette;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = stagePalette.edge
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final outline = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          Offset.zero & size,
          const Radius.circular(12),
        ).deflate(1),
      );
    for (final metric in outline.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += 12) {
        canvas.drawPath(metric.extractPath(d, d + 6), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedEdge oldDelegate) =>
      oldDelegate.stagePalette != stagePalette;
}

/// An option tile (the boards' `opt`): selected is outlined white with a
/// tick at its right.
class BoardOption extends StatelessWidget {
  /// Creates a [BoardOption].
  const new({
    required this.label,
    required this.selected,
    required this.onTap,
    this.minHeight = 64,
    this.sub,
    this.fontSize = 23,
    this.tickRoom = false,
    this.autofocus = false,
    super.key,
  });

  /// The words.
  final String label;

  /// The line under the words.
  final String? sub;

  /// The words' size.
  final double fontSize;

  /// Whether the words stay clear of the tick (`InstrMidiInput`).
  final bool tickRoom;

  /// Whether it takes focus when it appears (the encoder lands on it).
  final bool autofocus;

  /// Whether it is the one chosen.
  final bool selected;

  /// The action, or null when it is off.
  final VoidCallback? onTap;

  /// The tile's least height.
  final double minHeight;

  double get _edge => selected ? 3 : 2;

  @override
  Widget build(BuildContext context) => BoardTappable(
    semanticLabel: [label, ?sub].join(', '),
    selected: selected,
    autofocus: autofocus,
    radius: 14,
    onTap: onTap,
    builder: (context, pressed) => AnimatedContainer(
      duration: boardPressEase(pressed),
      curve: Curves.easeOut,
      constraints: BoxConstraints(minHeight: minHeight),
      // The chosen tile's edge is 1 px wider; the words stay where they are.
      padding: EdgeInsets.symmetric(
        horizontal: 16 - _edge,
        vertical: 10 - _edge,
      ),
      decoration: BoxDecoration(
        color: selected
            ? context.stagePalette.toast
            : pressed
            ? context.stagePalette.buttonPressed
            : context.stagePalette.sheet,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: selected
              ? context.stagePalette.ink
              : context.stagePalette.edge,
          width: _edge,
        ),
      ),
      child: Stack(
        clipBehavior: Clip.none,
        alignment: AlignmentDirectional.centerStart,
        children: [
          // Holds the tile's least height, so the label sits centred in it.
          SizedBox(height: minHeight - 20),
          Padding(
            padding: EdgeInsets.only(right: tickRoom ? 36 : 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                BoardText(label, size: fontSize, weight: FontWeight.w700),
                if (sub case final sub?)
                  BoardText(sub, size: 18, color: context.stagePalette.muted),
              ],
            ),
          ),
          if (selected)
            Positioned(
              // Level with a single line of words; in the corner beside two.
              top: sub == null ? 0 : 3,
              bottom: sub == null ? 0 : null,
              right: -3,
              child: Center(
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: context.stagePalette.ink,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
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

/// One choice among [values] as option tiles sharing the width.
class BoardChoice<T> extends StatelessWidget {
  /// Creates a [BoardChoice].
  const new({
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onSelected,
    this.keyOf,
    this.minHeight = 64,
    super.key,
  });

  /// The tiles' least height.
  final double minHeight;

  /// The choices.
  final List<T> values;

  /// The one chosen.
  final T selected;

  /// Each choice's words.
  final String Function(T value) labelOf;

  /// Each choice's key.
  final Key Function(T value)? keyOf;

  /// Chooses one.
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) => Row(
    spacing: 10,
    children: [
      for (final value in values)
        Expanded(
          child: BoardOption(
            key: keyOf?.call(value),
            label: labelOf(value),
            selected: value == selected,
            minHeight: minHeight,
            onTap: () => onSelected(value),
          ),
        ),
    ],
  );
}

/// A row that opens something (the boards' `link_row`): its label (23/700)
/// with an optional [sub] line, its [value] (22, muted) and a chevron,
/// ruled under unless [last].
class BoardLinkRow extends StatelessWidget {
  /// Creates a [BoardLinkRow].
  const new({
    required this.label,
    required this.onTap,
    this.value,
    this.sub,
    this.leading,
    this.last = false,
    this.autofocus = false,
    super.key,
  });

  /// The row's name.
  final String label;

  /// The line under the name.
  final String? sub;

  /// Before the name, with its own space around it (a control's dot).
  final Widget? leading;

  /// What it is set to.
  final String? value;

  /// Opens it.
  final VoidCallback? onTap;

  /// Whether it is the block's last row (no rule under it).
  final bool last;

  /// Whether it takes focus when it appears (the encoder lands on it).
  final bool autofocus;

  @override
  Widget build(BuildContext context) => BoardTappable(
    semanticLabel: [label, ?value].join(', '),
    radius: 4,
    autofocus: autofocus,
    onTap: onTap,
    builder: (context, pressed) => AnimatedContainer(
      duration: boardPressEase(pressed),
      curve: Curves.easeOut,
      constraints: const BoxConstraints(minHeight: 76),
      decoration: BoxDecoration(
        color: pressed ? context.stagePalette.buttonPressed : null,
        border: last
            ? null
            : Border(
                bottom: BorderSide(
                  color: context.stagePalette.bandRule,
                  width: 2,
                ),
              ),
      ),
      child: Row(
        spacing: 14,
        children: [
          // The value sits against the chevron, as the boards draw it.
          Expanded(
            flex: 3,
            child: Row(
              children: [
                ?leading,
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 3,
                    children: [
                      BoardText(label, size: 23, weight: FontWeight.w700),
                      if (sub case final sub?)
                        BoardText(
                          sub,
                          size: 18,
                          color: context.stagePalette.muted,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (value case final value?)
            Expanded(
              flex: 2,
              child: BoardText(
                value,
                size: 22,
                color: context.stagePalette.muted,
                align: TextAlign.end,
              ),
            ),
          BoardGlyphView(
            glyph: BoardGlyph.chevron,
            color: context.stagePalette.dim,
            size: 26,
            stroke: 2.6,
          ),
        ],
      ),
    ),
  );
}

/// A small capitals tag (`IN USE`, `MIDI`, `ALL CHANNELS`).
class BoardTag extends StatelessWidget {
  /// Creates a [BoardTag].
  const new(this.text, {super.key});

  /// The words, shown in capitals.
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    decoration: BoxDecoration(
      color: context.stagePalette.tag,
      borderRadius: BorderRadius.circular(8),
    ),
    child: BoardText(
      text.toUpperCase(),
      size: 18,
      weight: FontWeight.w800,
      color: context.stagePalette.muted,
      spacing: 1,
    ),
  );
}

/// A control's slider with its value at the end (the boards' `slider`):
/// the 56 px track, then the value (24/700, tabular) right-aligned.
class BoardSlider extends StatelessWidget {
  /// Creates a [BoardSlider].
  const new({
    required this.value,
    required this.valueText,
    required this.semanticLabel,
    required this.onChanged,
    this.onChangeEnd,
    this.onEditCancel,
    this.onDoubleTap,
    this.semanticValueBuilder,
    this.sliderKey,
    super.key,
  });

  /// Position in `0..1`.
  final double value;

  /// The readout.
  final String valueText;

  /// The accessible name.
  final String semanticLabel;

  /// Previews a position.
  final ValueChanged<double> onChanged;

  /// Commits a position.
  final ValueChanged<double>? onChangeEnd;

  /// Restores the opening value after an unfinished encoder edit.
  final ValueChanged<double>? onEditCancel;

  /// Restores the default.
  final VoidCallback? onDoubleTap;

  /// The announced value.
  final String Function(double value)? semanticValueBuilder;

  /// The track's key.
  final Key? sliderKey;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: LayoutBuilder(
          builder: (context, box) => LoopSlider(
            key: sliderKey,
            tone: LoopSliderTone.board,
            width: box.maxWidth,
            value: value,
            semanticLabel: semanticLabel,
            semanticValueBuilder: semanticValueBuilder,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
            onEditCancel: onEditCancel,
            onDoubleTap: onDoubleTap,
          ),
        ),
      ),
      const SizedBox(width: 16),
      ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 70),
        child: BoardText(
          valueText,
          size: 24,
          weight: FontWeight.w700,
          tabular: true,
          align: TextAlign.right,
        ),
      ),
    ],
  );
}

/// An on/off switch (the boards' `toggle`): 96 × 52, a white ground with a
/// dark knob at the right when on, a grey one at the left when off.
class BoardToggle extends StatelessWidget {
  /// Creates a [BoardToggle].
  const new({
    required this.on,
    required this.semanticLabel,
    required this.onTap,
    super.key,
  });

  /// Whether it is on.
  final bool on;

  /// What it switches, for a screen reader.
  final String semanticLabel;

  /// Flips it.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 160);
    return BoardTappable(
      semanticLabel: semanticLabel,
      selected: on,
      radius: 26,
      onTap: onTap,
      builder: (context, pressed) => AnimatedContainer(
        duration: duration,
        curve: Curves.easeOut,
        width: 96,
        height: 52,
        decoration: BoxDecoration(
          color: on ? context.stagePalette.ink : context.stagePalette.toggleOff,
          borderRadius: BorderRadius.circular(26),
        ),
        child: AnimatedAlign(
          duration: duration,
          curve: Curves.easeOut,
          alignment: on ? Alignment.centerRight : Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: AnimatedContainer(
              duration: duration,
              curve: Curves.easeOut,
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: on
                    ? context.stagePalette.band
                    : context.stagePalette.knobOff,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A list row in a box (the boards' `row`): its [name] (26/700) over an
/// optional [sub] line (20, muted), with [trailing] at the end; outlined
/// white when [selected], dimmed when [off].
class BoardRow extends StatelessWidget {
  /// Creates a [BoardRow].
  const new({
    required this.name,
    required this.onTap,
    this.sub,
    this.trailing,
    this.selected = false,
    this.off = false,
    this.height = 88,
    this.autofocus = false,
    super.key,
  });

  /// The row's name.
  final String name;

  /// The line under the name.
  final String? sub;

  /// What sits at the row's end (a tag, a badge).
  final Widget? trailing;

  /// Whether it is the chosen row.
  final bool selected;

  /// Whether it is shown dimmed (cannot be used).
  final bool off;

  /// The row's least height.
  final double height;

  /// Whether it takes focus when it appears (the encoder lands on it).
  final bool autofocus;

  /// Picks it.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: off ? 0.45 : 1,
    child: BoardTappable(
      semanticLabel: [name, ?sub].join(', '),
      selected: selected,
      radius: 14,
      autofocus: autofocus,
      onTap: onTap,
      builder: (context, pressed) => AnimatedContainer(
        duration: boardPressEase(pressed),
        curve: Curves.easeOut,
        constraints: BoxConstraints(minHeight: height),
        // The boards' 10 px pad sits on the browser's tighter line boxes;
        // Flutter's are taller, so the pad is what keeps a two-line row at
        // the board's height.
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? context.stagePalette.toast
              : pressed
              ? context.stagePalette.buttonPressed
              : context.stagePalette.sheet,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected
                ? context.stagePalette.ink
                : context.stagePalette.edge,
            width: selected ? 3 : 2,
          ),
        ),
        child: Row(
          spacing: 18,
          children: [
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  BoardText(name, size: 26, weight: FontWeight.w700),
                  if (sub case final sub?)
                    BoardText(sub, size: 20, color: context.stagePalette.muted),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    ),
  );
}

/// A button's label that changes as one button: the width eases to the new
/// label's over 160 ms (ease-out, held at [anchor]) while the old label
/// fades out over the first half and the new one fades in over the second,
/// never both at once. With reduced motion the width jumps and only the
/// fades run.
class BoardMorphLabel extends StatefulWidget {
  /// Creates a [BoardMorphLabel].
  const new({
    required this.label,
    required this.size,
    required this.weight,
    required this.color,
    this.anchor = AlignmentDirectional.centerStart,
    super.key,
  });

  /// The words.
  final String label;

  /// The side the label sits against.
  final AlignmentDirectional anchor;

  /// The font size.
  final double size;

  /// The weight.
  final FontWeight weight;

  /// The colour.
  final Color color;

  @override
  State<BoardMorphLabel> createState() => _BoardMorphLabelState();
}

class _BoardMorphLabelState extends State<BoardMorphLabel>
    with SingleTickerProviderStateMixin {
  static const _duration = Duration(milliseconds: 160);

  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: _duration,
    value: 1,
  );

  /// The label fading out, while it does.
  String? _old;

  @override
  void didUpdateWidget(BoardMorphLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.label == widget.label) return;
    // Mid-change, the label on screen now is the one that fades out.
    _old = _fade.value < 0.5 ? _old : oldWidget.label;
    unawaited(
      _fade.forward(from: 0).whenComplete(() {
        if (mounted) setState(() => _old = null);
      }),
    );
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final changing = _old != null;
    // The box takes the new label's width (eased unless motion is
    // reduced). While the label changes, that label is only a sizer and the
    // one on screen is drawn over the box as it is now, centred, so it
    // never sits outside the button's middle.
    final sizer = Opacity(
      opacity: changing ? 0 : 1,
      child: BoardText(
        widget.label,
        size: widget.size,
        weight: widget.weight,
        color: widget.color,
      ),
    );
    final box = reduced
        ? sizer
        : AnimatedSize(
            duration: _duration,
            curve: Curves.easeOut,
            alignment: widget.anchor,
            child: sizer,
          );
    // One Stack always, so the box keeps its size animation when a change
    // starts.
    return Stack(
      children: [
        box,
        if (changing)
          Positioned.fill(
            child: OverflowBox(
              maxWidth: double.infinity,
              child: AnimatedBuilder(
                animation: _fade,
                builder: (context, _) {
                  final t = _fade.value;
                  final showingOld = t < 0.5;
                  final opacity = Curves.easeOut.transform(
                    (showingOld ? 1 - 2 * t : 2 * t - 1).clamp(0.0, 1.0),
                  );
                  return Opacity(
                    opacity: opacity,
                    child: BoardText(
                      showingOld ? _old! : widget.label,
                      size: widget.size,
                      weight: widget.weight,
                      color: widget.color,
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }
}
