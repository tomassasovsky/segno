import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/common/explain.dart';
import 'package:segno/common/svg_path.dart';
import 'package:segno/theme/theme.dart';

/// The line glyphs Setup draws, copied from the boards' 24-unit SVG paths
/// (`gen_setup_pages.py`), drawn with round caps and joins.
enum SetupGlyph {
  /// The home's close cross.
  close('M6 6l12 12M18 6L6 18'),

  /// A page's way back to the Setup home.
  back('M15 5l-7 7 7 7'),

  /// A row's chevron.
  chevron('M9 5l7 7-7 7'),

  /// A chosen option's tick.
  tick('M5 12l5 5 9-10'),

  /// A stepper's minus.
  minus('M5 12h14'),

  /// A stepper's plus, and Save a chain's plus.
  plus('M12 5v14M5 12h14'),

  /// A mapping's arrow.
  arrow('M5 12h14M13 6l6 6-6 6'),

  /// A secured network's lock.
  lock('M7 11V8a5 5 0 0 1 10 0v3M6 11h12v9H6z'),

  /// Updates' download mark: a newer version is on offer or on its way.
  download('M12 4v12M6 11l6 6 6-6M5 20h14'),

  /// Updates' failure mark.
  alert('M12 6v8M12 18v.01'),

  /// A USB drive's mark (a package on it).
  usb(
    'M12 3V17M8 7L12 3L16 7M12 13L8 11V9M12 11L16 9V7 '
    'M14 19A2 2 0 1 1 10 19A2 2 0 1 1 14 19',
  );

  new(this.d);

  /// The board's path data in the 24-unit box.
  final String d;
}

/// Draws a [SetupGlyph] at [size] with the board's [stroke] (in 24 units).
class SetupGlyphIcon extends StatelessWidget {
  /// Creates a [SetupGlyphIcon].
  const new(
    this.glyph, {
    required this.size,
    required this.stroke,
    this.color,
    super.key,
  });

  /// Which glyph.
  final SetupGlyph glyph;

  /// The box's side.
  final double size;

  /// The stroke width in the 24-unit box.
  final double stroke;

  /// The stroke colour, or null for the usual one.
  final Color? color;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: SvgStrokePainter(
      d: glyph.d,
      stroke: stroke,
      color: color ?? context.setupPalette.ink,
    ),
  );
}

/// Strokes SVG path data drawn in a [box]-unit square, scaled to the size.
class SvgStrokePainter extends CustomPainter {
  /// Creates an [SvgStrokePainter].
  const new({
    required this.d,
    required this.stroke,
    required this.color,
    this.box = 24,
  });

  /// The path data.
  final String d;

  /// The stroke width in box units.
  final double stroke;

  /// The stroke colour.
  final Color color;

  /// The side of the viewBox the data is drawn in.
  final double box;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..scale(size.width / box, size.height / box)
      ..drawPath(
        svgPath(d),
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
  }

  @override
  bool shouldRepaint(SvgStrokePainter oldDelegate) =>
      oldDelegate.d != d ||
      oldDelegate.stroke != stroke ||
      oldDelegate.color != color ||
      oldDelegate.box != box;
}

/// The text styles the Setup boards use, in Inter.
abstract final class SetupText {
  /// A page's title in the band: 36/800.
  static TextStyle title(BuildContext context) => TextStyle(
    fontSize: 36,
    fontWeight: FontWeight.w800,
    color: context.setupPalette.ink,
    height: 1.2,
  );

  /// A block's title: 26 bold.
  static TextStyle blockTitle(BuildContext context) => TextStyle(
    fontSize: 26,
    fontWeight: FontWeight.w700,
    color: context.setupPalette.ink,
    height: 1.2,
  );

  /// A block's help: 19, muted, line height 1.3.
  static TextStyle help(BuildContext context) =>
      TextStyle(fontSize: 19, color: context.setupPalette.muted, height: 1.3);

  /// A row's label: 23 bold.
  static TextStyle rowLabel(BuildContext context) => TextStyle(
    fontSize: 23,
    fontWeight: FontWeight.w700,
    color: context.setupPalette.ink,
    height: 1.2,
  );

  /// A row's sub line: 18, muted.
  static TextStyle rowSub(BuildContext context) =>
      TextStyle(fontSize: 18, color: context.setupPalette.muted, height: 1.2);

  /// A row's value: 22, muted.
  static TextStyle rowValue(BuildContext context) =>
      TextStyle(fontSize: 22, color: context.setupPalette.muted, height: 1.2);
}

/// What the band's leading button does: the home closes Setup, a page goes
/// back to the home.
enum SetupLeading {
  /// The close cross.
  close,

  /// The back chevron.
  back,
}

/// The Setup frame every Setup screen shares: the 112 px band (the leading
/// button, the title, then [trailing] at the far end) over the board's body
/// inset.
///
/// Escape does what the leading button does.
class SetupFrame extends StatelessWidget {
  /// Creates a [SetupFrame].
  const new({
    required this.title,
    required this.body,
    this.leading = SetupLeading.back,
    this.onLeading,
    this.trailing,
    this.padding = pagePadding,
    super.key,
  });

  /// The title in the band.
  final String title;

  /// What the leading button shows.
  final SetupLeading leading;

  /// What the leading button does; null pops this route.
  final VoidCallback? onLeading;

  /// Shown at the band's far end.
  final Widget? trailing;

  /// Under the band.
  final Widget body;

  /// The body's inset.
  final EdgeInsets padding;

  /// A page's body inset (`padding: 14px 24px 18px`).
  static const EdgeInsets pagePadding = EdgeInsets.fromLTRB(24, 14, 24, 18);

  /// The band's height.
  static const double bandHeight = 112;

  @override
  Widget build(BuildContext context) {
    void lead() =>
        onLeading != null ? onLeading!() : Navigator.maybePop(context);
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): lead},
      child: Scaffold(
        backgroundColor: context.setupPalette.ground,
        body: DefaultTextStyle.merge(
          style: TextStyle(
            fontFamily: SurfaceTheme.displayFont,
            color: context.setupPalette.ink,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                height: bandHeight,
                padding: const EdgeInsets.symmetric(horizontal: 24),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      color: context.setupPalette.rule,
                      width: 2,
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    Transform.translate(
                      offset: const Offset(-12, 0),
                      child: _LeadingButton(leading: leading, onTap: lead),
                    ),
                    // The button's -12 margin pulls the title with it.
                    const SizedBox(width: 12 - 12),
                    Text(title, style: SetupText.title(context)),
                    const SizedBox(width: 24),
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: trailing,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SetupBodyFloor(
                  child: Padding(padding: padding, child: body),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A Setup page's body under its 112 px band. Where there is less room
/// than the board's body (in the Setup sheet, or a short window), the body
/// keeps the board's height at full size and scrolls instead of shrinking.
class SetupBodyFloor extends StatelessWidget {
  /// Creates a [SetupBodyFloor].
  const new({required this.child, super.key});

  /// The body.
  final Widget child;

  /// The board's body: 1080 less the band.
  static const double boardHeight = 1080 - SetupFrame.bandHeight;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final fits = constraints.maxHeight >= boardHeight;
      // One tree either way, so the body keeps its state when the room
      // changes.
      return SingleChildScrollView(
        primary: false,
        physics: fits ? const NeverScrollableScrollPhysics() : null,
        child: SizedBox(
          height: fits ? constraints.maxHeight : boardHeight,
          child: child,
        ),
      );
    },
  );
}

class _LeadingButton extends StatelessWidget {
  const new({required this.leading, required this.onTap});

  final SetupLeading leading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = switch (leading) {
      SetupLeading.close => MaterialLocalizations.of(context).closeButtonLabel,
      SetupLeading.back => MaterialLocalizations.of(context).backButtonTooltip,
    };
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        key: const Key('setup_leading'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox.square(
          dimension: 64,
          child: Center(
            child: SetupGlyphIcon(
              leading == SetupLeading.close
                  ? SetupGlyph.close
                  : SetupGlyph.back,
              size: 32,
              stroke: 2.6,
            ),
          ),
        ),
      ),
    );
  }
}

/// One focus stop on a Setup page: the encoder lands here and Enter or
/// Space activates it. It draws nothing of its own; the [SetupBlock] around
/// it shows the focus.
///
/// A finger on it dims its content to 40 % at once, as an iOS button does,
/// and the content eases back over [pressRelease] when the finger lifts or
/// slides away. No ink ripple.
class SetupFocusable extends StatefulWidget {
  /// Creates a [SetupFocusable].
  const new({
    required this.child,
    required this.onActivate,
    this.autofocus = false,
    this.focusNode,
    super.key,
  });

  /// The node the encoder lands on, when the page moves focus itself.
  final FocusNode? focusNode;

  /// The control.
  final Widget child;

  /// What the encoder's press, Enter, Space or a tap does; null leaves the
  /// stop out of focus.
  final VoidCallback? onActivate;

  /// Whether this stop takes focus when its page opens.
  final bool autofocus;

  /// The content's opacity while a finger is on it.
  static const double pressedOpacity = 0.4;

  /// How long the content takes to come back when the finger lifts.
  static const Duration pressRelease = Duration(milliseconds: 150);

  @override
  State<SetupFocusable> createState() => _SetupFocusableState();
}

class _SetupFocusableState extends State<SetupFocusable>
    with SingleTickerProviderStateMixin {
  /// 1 while pressed, easing to 0 after.
  late final AnimationController _press = AnimationController(
    vsync: this,
    duration: SetupFocusable.pressRelease,
  );

  late final Animation<double> _opacity = _press.drive(
    Tween<double>(begin: 1, end: SetupFocusable.pressedOpacity),
  );

  void _down() => _press.value = 1;

  void _up() => _press.animateBack(0, curve: Curves.easeOut);

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activate = widget.onActivate;
    return Actions(
      actions: {
        // The encoder's press.
        if (activate != null)
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              activate();
              return null;
            },
          ),
      },
      child: Focus(
        focusNode: widget.focusNode,
        canRequestFocus: activate != null,
        skipTraversal: activate == null,
        autofocus: widget.autofocus,
        onKeyEvent: (_, event) {
          if (activate == null ||
              event is KeyUpEvent ||
              (event.logicalKey != LogicalKeyboardKey.enter &&
                  event.logicalKey != LogicalKeyboardKey.numpadEnter &&
                  event.logicalKey != LogicalKeyboardKey.space)) {
            return KeyEventResult.ignored;
          }
          // A held key activates once. Its repeats stop here, or the app's
          // shortcuts would send them on as presses.
          if (event is KeyDownEvent) activate();
          return KeyEventResult.handled;
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: activate == null ? null : (_) => _down(),
          onTapUp: activate == null ? null : (_) => _up(),
          onTapCancel: activate == null ? null : _up,
          onTap: activate,
          child: FadeTransition(opacity: _opacity, child: widget.child),
        ),
      ),
    );
  }
}

/// A Setup block: the rounded card every setting sits in, its title (and
/// help) at the top, then [children] a [gap] apart. While a control inside
/// it has the encoder's focus its edge turns sky, with a ring outside, as the
/// boards draw the focused block.
class SetupBlock extends StatefulWidget {
  /// Creates a [SetupBlock].
  const new({
    required this.title,
    this.explain,
    this.help,
    this.helpColor,
    this.headRight,
    this.children = const [],
    this.gap = 14,
    super.key,
  });

  /// The block's title.
  final String title;

  /// What the setting does, behind a `?` after the title, or null for none.
  final String? explain;

  /// The line under the title.
  final String? help;

  /// The line's colour when it reports an outcome (amber or red), or null for
  /// the muted one.
  final Color? helpColor;

  /// At the head's far end (a switch, a button, a status).
  final Widget? headRight;

  /// The block's controls.
  final List<Widget> children;

  /// The gap between the head and each child.
  final double gap;

  @override
  State<SetupBlock> createState() => _SetupBlockState();
}

class _SetupBlockState extends State<SetupBlock> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final help = widget.help;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) => setState(() => _focused = focused),
      child: Explained(
        title: widget.title,
        text: widget.explain,
        child: SetupCard(
          focused: _focused,
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ExplainMark(
                          title: Text(
                            widget.title,
                            style: SetupText.blockTitle(context),
                          ),
                        ),
                        if (help != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            help,
                            style: SetupText.help(context)
                                .copyWith(color: widget.helpColor),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (widget.headRight case final right?) ...[
                    const SizedBox(width: 12),
                    right,
                  ],
                ],
              ),
              for (final child in widget.children) ...[
                if (child is! Spacer && child is! Expanded)
                  SizedBox(height: widget.gap),
                child,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The card a [SetupBlock] draws: radius 18 on the block ground, a 2 px
/// edge, or the 3 px sky edge with its ring while [focused].
class SetupCard extends StatelessWidget {
  /// Creates a [SetupCard].
  const new({
    required this.child,
    required this.focused,
    this.padding = EdgeInsets.zero,
    this.ground,
    this.edge,
    super.key,
  });

  /// The card's content.
  final Widget child;

  /// Whether the encoder's focus is inside.
  final bool focused;

  /// The content's inset inside the edge.
  final EdgeInsets padding;

  /// A gradient ground instead of the block ground.
  final Gradient? ground;

  /// The edge colour when not focused, or null for the usual one.
  final Color? edge;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: const Duration(milliseconds: 120),
    curve: Curves.easeOut,
    padding: padding,
    decoration: BoxDecoration(
      color: ground == null ? context.setupPalette.block : null,
      gradient: ground,
      borderRadius: BorderRadius.circular(18),
      border: focused
          ? Border.all(color: context.setupPalette.focus, width: 3)
          : Border.all(color: edge ?? context.setupPalette.rule, width: 2),
      boxShadow: focused
          ? [BoxShadow(color: context.setupPalette.focusRing, spreadRadius: 3)]
          : null,
    ),
    child: child,
  );
}

/// One option in a row of choices: the chosen one has a 3 px white edge and
/// a white tick badge: beside a label that is alone on the tick's line,
/// otherwise in the corner. [picture] sits over the label and [sub] under it.
/// The words keep clear of the tick's corner whether or not the option is
/// chosen, so they never move and it never covers them.
class SetupOption extends StatelessWidget {
  /// Creates a [SetupOption].
  const new({
    required this.label,
    required this.selected,
    required this.onTap,
    this.picture,
    this.sub,
    this.minHeight = 64,
    this.size = 23,
    this.underTick = false,
    this.dimChosen = false,
    this.autofocus = false,
    super.key,
  });

  /// The option's name.
  final String label;

  /// Whether it is the chosen one, or null for a card that opens something
  /// and is never chosen: it has no tick and keeps no room for one.
  final bool? selected;

  /// Chooses it; null shows it disabled.
  final VoidCallback? onTap;

  /// A picture over the label.
  final Widget? picture;

  /// A line under the label.
  final String? sub;

  /// The option's least height.
  final double minHeight;

  /// The label's size: 23, or 21 in a row of four.
  final double size;

  /// Whether the words sit under the tick's corner, across the card's whole
  /// width, rather than beside it: for a narrow card with height to spare.
  final bool underTick;

  /// Whether it dims while disabled even as the chosen one, for a choice that
  /// is kept but does nothing now.
  final bool dimChosen;

  /// Whether it takes focus when its page opens.
  final bool autofocus;

  /// How far the tick sits inside the edge, from the top and the right.
  static const double _tickInset = 10;

  /// The least space between the tick and the words beside it.
  static const double _tickGap = 8;

  @override
  Widget build(BuildContext context) {
    final side = size < 23 ? 12.0 : 14.0;
    const tickEnd = _tickInset + SetupTickBadge.size;
    final ticks = this.selected != null;
    final selected = this.selected ?? false;
    final edge = selected ? 3.0 : 2.0;
    final sub = this.sub;
    final picture = this.picture;
    return Semantics(
      button: true,
      selected: this.selected,
      enabled: onTap != null,
      label: label,
      excludeSemantics: true,
      child: SetupFocusable(
        autofocus: autofocus,
        onActivate: onTap,
        child: Opacity(
          opacity: onTap == null && (dimChosen || !selected) ? 0.4 : 1,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            constraints: BoxConstraints(minHeight: minHeight),
            decoration: BoxDecoration(
              color: selected
                  ? context.setupPalette.optionChosen
                  : context.setupPalette.option,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected
                    ? context.setupPalette.ink
                    : context.setupPalette.line,
                width: edge,
              ),
            ),
            child: Stack(
              // In a card with no set height the words sit in the middle too,
              // where the tick is.
              alignment: AlignmentDirectional.centerStart,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    side,
                    underTick ? tickEnd + 2 : 8,
                    // Under a picture the words start below the tick.
                    !ticks || underTick || picture != null
                        ? side
                        : tickEnd + _tickGap,
                    8,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (picture != null) ...[
                        picture,
                        const SizedBox(height: 6),
                      ],
                      // A label longer than the card (a longer language)
                      // shrinks to fit rather than run past the edge. Its
                      // line keeps its height, so a picture over it stays
                      // level with the ones beside it.
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: MediaQuery.textScalerOf(context)
                              .scale(size * 1.2)
                              .roundToDouble(),
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            label,
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              fontSize: size,
                              fontWeight: FontWeight.w700,
                              color: context.setupPalette.ink,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ),
                      if (sub != null) ...[
                        const SizedBox(height: 6),
                        Text(sub, style: SetupText.rowSub(context)),
                      ],
                    ],
                  ),
                ),
                if (ticks)
                  SetupTickPlace(
                    inset: _tickInset,
                    labelAlone: picture == null && sub == null && !underTick,
                    child: AnimatedOpacity(
                      opacity: selected ? 1 : 0,
                      duration: const Duration(milliseconds: 120),
                      child: const SetupTickBadge(),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Where an option card's tick sits in the card's [Stack]: [inset] from the
/// top right corner, or level with the label when the label is alone in the
/// card ([labelAlone]) and the corner would put the two on one line, a few
/// pixels apart. In a card tall enough to part them the tick keeps the corner.
class SetupTickPlace extends StatelessWidget {
  /// Creates a [SetupTickPlace].
  const new({
    required this.inset,
    required this.labelAlone,
    required this.child,
    super.key,
  });

  /// The tick's distance from the top and the right.
  final double inset;

  /// Whether the card holds one label, centred, and nothing else.
  final bool labelAlone;

  /// The tick.
  final Widget child;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: CustomSingleChildLayout(
      delegate: _TickPlace(inset: inset, labelAlone: labelAlone),
      child: child,
    ),
  );
}

class _TickPlace extends SingleChildLayoutDelegate {
  const new({required this.inset, required this.labelAlone});

  final double inset;
  final bool labelAlone;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final middle = (size.height - childSize.height) / 2;
    // One line: the card's middle falls within the corner's disc.
    final level = labelAlone && middle - inset < childSize.height / 2;
    return Offset(size.width - inset - childSize.width, level ? middle : inset);
  }

  @override
  bool shouldRelayout(_TickPlace oldDelegate) =>
      oldDelegate.inset != inset || oldDelegate.labelAlone != labelAlone;
}

/// The chosen option's badge: a 30 px white disc with the tick.
class SetupTickBadge extends StatelessWidget {
  /// Creates a [SetupTickBadge].
  const new({super.key});

  /// The disc's diameter.
  static const double size = 30;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: context.setupPalette.ink,
      shape: BoxShape.circle,
    ),
    alignment: Alignment.center,
    child: SetupGlyphIcon(
      SetupGlyph.tick,
      size: 20,
      stroke: 3,
      color: context.setupPalette.ground,
    ),
  );
}

/// One choice drawn as a row of [SetupOption]s, 10 px apart, each taking an
/// equal share of the row and the row's whole height.
class SetupChoice<T> extends StatelessWidget {
  /// Creates a [SetupChoice].
  const new({
    required this.values,
    required this.selected,
    required this.label,
    required this.onChanged,
    this.sub,
    this.picture,
    this.minHeight = 64,
    this.size = 23,
    this.underTick = false,
    this.dimChosen = false,
    this.flex,
    this.enabled,
    this.keyOf,
    super.key,
  });

  /// The options, in order.
  final List<T> values;

  /// The chosen one, if any.
  final T? selected;

  /// An option's name.
  final String Function(T value) label;

  /// An option's sub line.
  final String? Function(T value)? sub;

  /// An option's picture.
  final Widget? Function(T value, {required bool selected})? picture;

  /// Chooses one; null shows the row disabled.
  final ValueChanged<T>? onChanged;

  /// Each option's least height.
  final double minHeight;

  /// The labels' size.
  final double size;

  /// Whether each option's words sit under its tick
  /// ([SetupOption.underTick]).
  final bool underTick;

  /// Whether a disabled row dims its chosen option too
  /// ([SetupOption.dimChosen]).
  final bool dimChosen;

  /// Each option's share of the row; equal when null.
  final int Function(T value)? flex;

  /// Whether one option can be chosen; all are when null.
  final bool Function(T value)? enabled;

  /// Each option's key; `setup_option_<value>` when null.
  final Key Function(T value)? keyOf;

  @override
  Widget build(BuildContext context) {
    final onChanged = this.onChanged;
    // Each option as tall as the tallest, in a block of any height.
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, value) in values.indexed) ...[
            if (i > 0) const SizedBox(width: 10),
            Expanded(
              flex: flex?.call(value) ?? 1,
              child: SetupOption(
                key:
                    keyOf?.call(value) ??
                    Key('setup_option_${value is Enum ? value.name : value}'),
                label: label(value),
                sub: sub?.call(value),
                picture: picture?.call(value, selected: value == selected),
                selected: value == selected,
                minHeight: minHeight,
                size: size,
                underTick: underTick,
                dimChosen: dimChosen,
                onTap: onChanged == null || !(enabled?.call(value) ?? true)
                    ? null
                    : () => onChanged(value),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A Setup button, 64 high: outlined, or [primary] in white.
class SetupButton extends StatelessWidget {
  /// Creates a [SetupButton].
  const new({
    required this.label,
    required this.onTap,
    this.primary = false,
    this.focusNode,
    this.autofocus = false,
    super.key,
  });

  /// The node the encoder lands on, when the page moves focus itself.
  final FocusNode? focusNode;

  /// The button's words.
  final String label;

  /// What it does; null shows it disabled.
  final VoidCallback? onTap;

  /// The white button, for the page's main action.
  final bool primary;

  /// Whether the encoder starts on it when its page or sheet opens.
  final bool autofocus;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: onTap != null,
    label: label,
    excludeSemantics: true,
    child: SetupFocusable(
      focusNode: focusNode,
      autofocus: autofocus,
      onActivate: onTap,
      child: Opacity(
        opacity: onTap == null ? 0.4 : 1,
        child: Container(
          height: 64,
          // The board's 26 a side: 26 inside a primary, 24 plus the 2 px
          // edge outlined.
          padding: EdgeInsets.symmetric(horizontal: primary ? 26 : 24),
          decoration: BoxDecoration(
            color: primary ? context.setupPalette.ink : null,
            borderRadius: BorderRadius.circular(12),
            border: primary
                ? null
                : Border.all(color: context.setupPalette.line, width: 2),
          ),
          // As wide as its words, wherever it sits.
          child: Center(
            widthFactor: 1,
            child: Text(
              label,
              maxLines: 1,
              style: TextStyle(
                fontSize: 23,
                fontWeight: primary ? FontWeight.w800 : FontWeight.w700,
                color: primary
                    ? context.setupPalette.ground
                    : context.setupPalette.buttonText,
                height: 1.2,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Which edge of a [SetupMorphButton] stays put while its width changes.
enum SetupMorphAnchor {
  /// The leading edge: the button sits against the start of its slot.
  start,

  /// The trailing edge: the button sits against the end of its slot.
  end,
}

/// A [SetupButton] whose label, look ([primary]) and action can change:
/// one button that turns into the next, not two swapped.
///
/// On a change its width, fill, edge and label colour ease over 160 ms
/// (ease-out) with the [anchor] edge held in place; the old label fades out
/// over the first 80 ms and the new one fades in over the last 80, never
/// both at once. With reduced motion it changes at once.
class SetupMorphButton extends StatefulWidget {
  /// Creates a [SetupMorphButton].
  const new({
    required this.label,
    required this.onTap,
    this.primary = false,
    this.anchor = SetupMorphAnchor.start,
    this.focusNode,
    super.key,
  });

  /// The button's words now.
  final String label;

  /// What it does now; null shows it disabled.
  final VoidCallback? onTap;

  /// The white button, for the page's main action.
  final bool primary;

  /// The edge that stays put while the width changes.
  final SetupMorphAnchor anchor;

  /// The node the encoder lands on, when the page moves focus itself.
  final FocusNode? focusNode;

  /// How long a change takes.
  static const Duration duration = Duration(milliseconds: 160);

  @override
  State<SetupMorphButton> createState() => _SetupMorphButtonState();
}

/// What a [SetupMorphButton] looks like at one end of a change.
typedef _MorphLook = ({String label, bool primary, bool enabled});

class _SetupMorphButtonState extends State<SetupMorphButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: SetupMorphButton.duration,
    value: 1,
  );

  late _MorphLook _from = _look(widget);

  static _MorphLook _look(SetupMorphButton button) => (
    label: button.label,
    primary: button.primary,
    enabled: button.onTap != null,
  );

  @override
  void didUpdateWidget(SetupMorphButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = _look(oldWidget);
    if (before == _look(widget)) return;
    // A change mid-way starts from the look the old one had reached.
    _from = _controller.value < 0.5 ? _from : before;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    } else {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  static TextStyle _style({required bool primary}) => TextStyle(
    // Measured in the face it is drawn in.
    fontFamily: SurfaceTheme.displayFont,
    fontSize: 23,
    fontWeight: primary ? FontWeight.w800 : FontWeight.w700,
    height: 1.2,
  );

  /// The button's width for [look]: its words, the inset and the edge.
  double _width(BuildContext context, _MorphLook look) {
    final painter = TextPainter(
      text: TextSpan(
        text: look.label,
        style: _style(primary: look.primary),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    // The board's 26 a side, edge included, primary or outlined.
    return width.ceilToDouble() + 2 * 26;
  }

  @override
  Widget build(BuildContext context) {
    final to = _look(widget);
    final from = _from;
    return Semantics(
      button: true,
      enabled: widget.onTap != null,
      label: widget.label,
      excludeSemantics: true,
      child: SetupFocusable(
        focusNode: widget.focusNode,
        onActivate: widget.onTap,
        child: Align(
          alignment: widget.anchor == SetupMorphAnchor.start
              ? AlignmentDirectional.centerStart
              : AlignmentDirectional.centerEnd,
          heightFactor: 1,
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final t = Curves.easeOut.transform(_controller.value);
              Color fill(_MorphLook look) => look.primary
                  ? context.setupPalette.ink
                  : context.setupPalette.ink.withValues(alpha: 0);
              Color edge(_MorphLook look) => look.primary
                  ? context.setupPalette.ink
                  : context.setupPalette.line;
              Color ink(_MorphLook look) => look.primary
                  ? context.setupPalette.ground
                  : context.setupPalette.buttonText;
              double opacity(_MorphLook look) => look.enabled ? 1 : 0.4;
              // The old words over the first half, the new over the second.
              final showsNew = _controller.value >= 0.5;
              final shown = showsNew ? to : from;
              final half = showsNew
                  ? (_controller.value - 0.5) * 2
                  : 1 - _controller.value * 2;
              return Opacity(
                opacity: lerpDouble(opacity(from), opacity(to), t)!,
                child: Container(
                  width: lerpDouble(
                    _width(context, from),
                    _width(context, to),
                    t,
                  ),
                  height: 64,
                  alignment: Alignment.center,
                  // A fading label wider than the narrowing box stays inside.
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: Color.lerp(fill(from), fill(to), t),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: Color.lerp(edge(from), edge(to), t)!,
                      width: 2,
                    ),
                  ),
                  child: Opacity(
                    opacity: half.clamp(0.0, 1.0),
                    child: Text(
                      shown.label,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.visible,
                      style: _style(primary: shown.primary)
                          .copyWith(color: Color.lerp(ink(from), ink(to), t)),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// A row that leads somewhere: its label (and sub line), a value, and the
/// chevron, at least 76 high, with a rule under it unless it is [last].
class SetupLinkRow extends StatelessWidget {
  /// Creates a [SetupLinkRow].
  const new({
    required this.label,
    required this.onTap,
    this.explain,
    this.value,
    this.sub,
    this.off,
    this.last = false,
    this.leading,
    this.minHeight = 76,
    this.labelSize = 23,
    this.trailing,
    super.key,
  });

  /// The row's name.
  final String label;

  /// What the setting does, behind a `?` after the label, or null for none.
  final String? explain;

  /// Where it leads; null shows it without a way in.
  final VoidCallback? onTap;

  /// The value before the chevron.
  final String? value;

  /// The line under the label.
  final String? sub;

  /// Why the row cannot be opened, in place of [sub]: the row fades and this
  /// stays readable. Null while it can be.
  final String? off;

  /// Whether it is the last row (no rule under it).
  final bool last;

  /// Before the label (a network's bars).
  final Widget? leading;

  /// The row's least height.
  final double minHeight;

  /// The label's size.
  final double labelSize;

  /// Between the value and the chevron (a lock, a level).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final value = this.value;
    final sub = off ?? this.sub;
    final opacity = off == null ? 1.0 : 0.4;
    return Explained(
      title: label,
      text: explain,
      child: Semantics(
        button: onTap != null,
        label: [label, ?value, ?sub].join(', '),
        excludeSemantics: true,
        child: SetupFocusable(
          onActivate: onTap,
          child: Container(
            // The board's min-height is the content's; the rule adds to it.
            constraints: BoxConstraints(minHeight: minHeight + (last ? 0 : 2)),
            decoration: last
                ? null
                : BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: context.setupPalette.rule,
                        width: 2,
                      ),
                    ),
                  ),
            child: Row(
              children: [
                if (leading case final leading?) ...[
                  leading,
                  const SizedBox(width: 18),
                ],
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Opacity(
                        opacity: opacity,
                        child: ExplainMark(
                          title: Text(
                            label,
                            style: SetupText.rowLabel(context)
                                .copyWith(fontSize: labelSize),
                          ),
                        ),
                      ),
                      if (sub != null) ...[
                        const SizedBox(height: 3),
                        Text(sub, style: SetupText.rowSub(context)),
                      ],
                    ],
                  ),
                ),
                if (value != null) ...[
                  const SizedBox(width: 14),
                  // A long value (an instrument's note action) ends in an
                  // ellipsis rather than pushing the label out.
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 360),
                    child: Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SetupText.rowValue(context),
                    ),
                  ),
                ],
                if (trailing case final trailing?) ...[
                  const SizedBox(width: 14),
                  trailing,
                ],
                const SizedBox(width: 14),
                Opacity(
                  opacity: opacity,
                  child: SetupGlyphIcon(
                    SetupGlyph.chevron,
                    size: 26,
                    stroke: 2.6,
                    color: context.setupPalette.dim,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A row that states a fact: its label, then its value at the far end, 78
/// high with a rule under it unless it is [last]. No chevron: a fact row
/// with [onTap] opens what it names (the notices), and [trailing] sits after
/// the value (Rename).
class SetupFactRow extends StatelessWidget {
  /// Creates a [SetupFactRow].
  const new({
    required this.label,
    this.value,
    this.sub,
    this.trailing,
    this.onTap,
    this.last = false,
    super.key,
  });

  /// The fact's name.
  final String label;

  /// The line under the name (where the fact came from).
  final String? sub;

  /// The fact, muted at the far end.
  final String? value;

  /// After the value (a button).
  final Widget? trailing;

  /// What the row opens; null leaves it out of the encoder's way.
  final VoidCallback? onTap;

  /// Whether it is the last row (no rule under it).
  final bool last;

  @override
  Widget build(BuildContext context) {
    final value = this.value;
    final sub = this.sub;
    final row = Container(
      constraints: const BoxConstraints(minHeight: 78),
      // The rule's height, so the last row's words sit where the others' do.
      padding: last ? const EdgeInsets.only(bottom: 2) : null,
      decoration: last
          ? null
          : BoxDecoration(
              border: Border(
                bottom: BorderSide(color: context.setupPalette.rule, width: 2),
              ),
            ),
      child: Row(
        children: [
          if (sub == null)
            Text(label, style: SetupText.rowLabel(context))
          else
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: SetupText.rowLabel(context)),
                const SizedBox(height: 3),
                Text(sub, style: SetupText.rowSub(context)),
              ],
            ),
          const SizedBox(width: 18),
          Expanded(
            child: value == null
                ? const SizedBox.shrink()
                : Text(
                    value,
                    textAlign: TextAlign.end,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: SetupText.rowValue(context),
                  ),
          ),
          if (trailing case final trailing?) ...[
            const SizedBox(width: 30),
            trailing,
          ],
        ],
      ),
    );
    final onTap = this.onTap;
    if (onTap == null) {
      return Semantics(
        label: [label, ?value, ?sub].join(', '),
        container: true,
        child: row,
      );
    }
    return Semantics(
      button: true,
      label: [label, ?value, ?sub].join(', '),
      excludeSemantics: true,
      child: SetupFocusable(onActivate: onTap, child: row),
    );
  }
}

/// A row to pick from a list (an update package, an interface): an
/// optional [leading] mark, the [label] and its [sub] line, then [trailing]
/// at the far end. The picked row has the white 3 px edge; [onTap] null dims
/// it to 40 % and leaves it out of the encoder's way.
class SetupPickRow extends StatelessWidget {
  /// Creates a [SetupPickRow].
  const new({
    required this.label,
    required this.selected,
    required this.onTap,
    this.sub,
    this.leading,
    this.trailing,
    this.minHeight = 112,
    this.labelSize = 32,
    this.autofocus = false,
    super.key,
  });

  /// The row's name.
  final String label;

  /// Whether it is the picked row.
  final bool selected;

  /// Picks it; null shows it dimmed.
  final VoidCallback? onTap;

  /// The line under the label.
  final String? sub;

  /// Before the label (the USB mark).
  final Widget? leading;

  /// At the far end (a tag, a status).
  final Widget? trailing;

  /// The row's least height.
  final double minHeight;

  /// The label's size.
  final double labelSize;

  /// Whether the row takes focus when its page opens.
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final sub = this.sub;
    return Semantics(
      button: true,
      selected: selected,
      enabled: onTap != null,
      label: [label, ?sub].join(', '),
      excludeSemantics: true,
      child: SetupFocusable(
        autofocus: autofocus,
        onActivate: onTap,
        child: Opacity(
          opacity: onTap == null ? 0.4 : 1,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            constraints: BoxConstraints(minHeight: minHeight),
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 10),
            decoration: BoxDecoration(
              color: selected ? context.setupPalette.optionChosen : null,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected
                    ? context.setupPalette.ink
                    : context.setupPalette.pickEdge,
                width: selected ? 3 : 2,
              ),
            ),
            child: Row(
              children: [
                if (leading case final leading?) ...[
                  leading,
                  const SizedBox(width: 24),
                ],
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SetupText.rowLabel(context)
                            .copyWith(fontSize: labelSize),
                      ),
                      if (sub != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SetupText.rowSub(context)
                              .copyWith(fontSize: 21),
                        ),
                      ],
                    ],
                  ),
                ),
                if (trailing case final trailing?) ...[
                  const SizedBox(width: 18),
                  trailing,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A small tag on a row (IN USE): bold capitals on a dark ground.
class SetupTag extends StatelessWidget {
  /// Creates a [SetupTag].
  const new(this.label, {super.key});

  /// The tag's words.
  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    decoration: BoxDecoration(
      color: context.setupPalette.tag,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w800,
        color: context.setupPalette.muted,
        letterSpacing: 0.5,
        height: 1.2,
      ),
    ),
  );
}

/// A Setup slider: a 56 high track filled to [value] with a white line at
/// the edge, the value's words beside it, and the ends' names under it.
///
/// Drag or tap sets it, and the arrow keys step it by [step]. The encoder's
/// press takes hold of it: turns step it until another press, or the focus
/// leaving, ends the change there.
/// A drag that never ends, because the gesture was cancelled or the slider
/// went away under the finger, tells [onChangeCancel] instead of
/// [onChangeEnd], so a caller can drop the value it was previewing.
class SetupSlider extends StatefulWidget {
  /// Creates a [SetupSlider].
  const new({
    required this.value,
    required this.label,
    required this.onChanged,
    this.onChangeEnd,
    this.onChangeCancel,
    this.low,
    this.high,
    this.step = 0.05,
    this.semanticLabel,
    this.labelOf,
    this.onDoubleTap,
    this.onStep,
    this.onDragBy,
    this.widestLabels = const [],
    super.key,
  });

  /// Where the slider is, 0 to 1.
  final double value;

  /// The value in words.
  final String label;

  /// Moves it; null, with no [onDragBy], shows it as a readout.
  final ValueChanged<double>? onChanged;

  /// Told when a drag ends.
  final ValueChanged<double>? onChangeEnd;

  /// Told when a drag stops without ending: the gesture was cancelled, the
  /// slider was turned off, or
  /// the slider was taken away while the finger was still on it.
  final VoidCallback? onChangeCancel;

  /// The left end's name.
  final String? low;

  /// The right end's name.
  final String? high;

  /// How far one encoder step moves it.
  final double step;

  /// What a screen reader calls it.
  final String? semanticLabel;

  /// The words for any position; with it a screen reader can step the
  /// slider up and down and hear the value it would reach.
  final String Function(double value)? labelOf;

  /// Puts it back where it starts, on a double tap (a pan to the centre, a
  /// trim to zero); null for a slider with no such place.
  final VoidCallback? onDoubleTap;

  /// Takes one encoder or screen reader step, 1 up or -1 down, in place of
  /// [onChanged] and [onChangeEnd], for a value that is stepped by more than
  /// this slider; null to move by [step].
  final ValueChanged<int>? onStep;

  /// Told how far a drag has gone, as a share of the track, in place of
  /// [onChanged], for a value a stray touch must not change; a tap then does
  /// nothing.
  final ValueChanged<double>? onDragBy;

  /// The widest words [label] takes, which it keeps room for, so the track is
  /// as wide at every value.
  final List<String> widestLabels;

  @override
  State<SetupSlider> createState() => _SetupSliderState();
}

class _SetupSliderState extends State<SetupSlider> {
  /// Whether a drag has started and not yet ended.
  bool _dragging = false;

  /// Where the finger was when the drag started and how wide the track was,
  /// in pixels.
  ({double at, double width}) _dragStart = (at: 0, width: 1);

  /// Where the encoder has it, from the press that took hold of it to the one
  /// that lets go; null while it does not hold it. Turns can come faster than
  /// the new [SetupSlider.value] does.
  double? _held;

  /// Whether a turn moved it since the encoder took hold.
  bool _turned = false;

  bool get _enabled => widget.onChanged != null || widget.onDragBy != null;

  void _onPress() {
    if (_held != null) return _letGo();
    if (_enabled) _held = widget.value;
  }

  void _onTurn(int delta) {
    final held = _held;
    if (held == null || !_enabled) return;
    if (widget.onStep case final onStep?) {
      for (var step = 0; step < delta.abs(); step++) {
        onStep(delta.sign);
      }
      return;
    }
    _turned = true;
    final to = (held + delta * widget.step).clamp(0.0, 1.0);
    _held = to;
    widget.onChanged?.call(to);
  }

  /// Ends the encoder's change where it is.
  void _letGo() {
    final held = _held;
    final turned = _turned;
    _drop();
    if (held == null || !turned) return;
    // Turned off under the hand otherwise.
    _enabled ? widget.onChangeEnd?.call(held) : widget.onChangeCancel?.call();
  }

  /// The finger, the keyboard or something else sets it now.
  void _drop() {
    _held = null;
    _turned = false;
  }

  @override
  void didUpdateWidget(SetupSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Set elsewhere before the first turn: the turns start from there.
    if (_held != null && !_turned) _held = widget.value;
  }

  @override
  void dispose() {
    final cancel = widget.onChangeCancel;
    // Told after the frame, since the tree is being taken down now and the
    // caller may change state others are listening to.
    if ((_dragging || _turned) && cancel != null) scheduleMicrotask(cancel);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final value = widget.value;
    final label = widget.label;
    final onDoubleTap = widget.onDoubleTap;
    final labelOf = widget.labelOf;
    final onChanged = widget.onChanged;
    final onDragBy = widget.onDragBy;
    final enabled = _enabled;
    // A readout ends no change either.
    final onChangeEnd = enabled ? widget.onChangeEnd : null;
    void set(double to) {
      _drop();
      onChanged?.call(to.clamp(0, 1));
    }

    final low = widget.low;
    final high = widget.high;
    final stepped = enabled ? labelOf : null;
    void step(int by) {
      _drop();
      final onStep = widget.onStep;
      if (onStep != null) {
        if (enabled) onStep(by);
        return;
      }
      final to = value + by * widget.step;
      set(to);
      onChangeEnd?.call(to.clamp(0, 1));
    }

    final labelStyle = TextStyle(
      fontSize: 24,
      fontWeight: FontWeight.w700,
      color: context.setupPalette.ink,
      height: 1.2,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final labelWidth = [
      70.0,
      for (final words in widget.widestLabels)
        TextPainter.computeMaxIntrinsicWidth(
          text: TextSpan(
            text: words,
            style: DefaultTextStyle.of(context).style.merge(labelStyle),
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        ).ceilToDouble(),
    ].reduce(math.max);

    return Semantics(
      container: true,
      slider: true,
      label: widget.semanticLabel,
      value: label,
      increasedValue: stepped == null
          ? null
          : stepped((value + widget.step).clamp(0, 1)),
      decreasedValue: stepped == null
          ? null
          : stepped((value - widget.step).clamp(0, 1)),
      onIncrease: stepped == null ? null : () => step(1),
      onDecrease: stepped == null ? null : () => step(-1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Actions(
                  actions: {
                    ActivateIntent: CallbackAction<ActivateIntent>(
                      onInvoke: (_) {
                        _onPress();
                        return null;
                      },
                    ),
                    EncoderTurnIntent: EncoderDraftAction(
                      isDrafting: () => _held != null,
                      onTurn: _onTurn,
                    ),
                  },
                  child: Focus(
                    canRequestFocus: enabled,
                    skipTraversal: !enabled,
                    onFocusChange: (focused) {
                      if (!focused) _letGo();
                    },
                    onKeyEvent: (_, event) {
                      if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                        return KeyEventResult.ignored;
                      }
                      if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                        step(-1);
                        return KeyEventResult.handled;
                      }
                      if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                        step(1);
                        return KeyEventResult.handled;
                      }
                      return KeyEventResult.ignored;
                    },
                    // Measured at the gesture, not in a LayoutBuilder, so a
                    // block can size itself to the slider's intrinsic height.
                    child: Builder(
                      builder: (context) {
                        double at(Offset local) =>
                            local.dx / context.size!.width;
                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onDoubleTap: !enabled || onDoubleTap == null
                              ? null
                              : () {
                                  _drop();
                                  onDoubleTap();
                                },
                          onTapUp: onDragBy == null
                              ? (details) {
                                  set(at(details.localPosition));
                                  onChangeEnd?.call(
                                    at(details.localPosition).clamp(0, 1),
                                  );
                                }
                              : null,
                          onHorizontalDragStart: (details) {
                            _drop();
                            _dragging = true;
                            _dragStart = (
                              at: details.localPosition.dx,
                              width: context.size!.width,
                            );
                            if (onDragBy == null) {
                              set(at(details.localPosition));
                            }
                          },
                          onHorizontalDragUpdate: (details) => onDragBy == null
                              ? set(at(details.localPosition))
                              : onDragBy(
                                  (details.localPosition.dx - _dragStart.at) /
                                      _dragStart.width,
                                ),
                          onHorizontalDragEnd: (_) {
                            _dragging = false;
                            if (!enabled) {
                              // Turned off under the finger.
                              widget.onChangeCancel?.call();
                            } else {
                              onChangeEnd?.call(widget.value.clamp(0, 1));
                            }
                          },
                          onHorizontalDragCancel: () {
                            _drop();
                            _dragging = false;
                            widget.onChangeCancel?.call();
                          },
                          child: SetupSliderTrack(value: value),
                        );
                      },
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              ConstrainedBox(
                constraints: BoxConstraints(minWidth: labelWidth),
                // The slider's value already says it.
                child: ExcludeSemantics(
                  child: Text(
                    label,
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    style: labelStyle,
                  ),
                ),
              ),
            ],
          ),
          if (low != null || high != null) ...[
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(low ?? '', style: SetupText.rowSub(context)),
                Text(high ?? '', style: SetupText.rowSub(context)),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// A slider's track alone: 56 high, radius 12, filled to [value] with the
/// 4 px white line at the fill's edge.
class SetupSliderTrack extends StatelessWidget {
  /// Creates a [SetupSliderTrack].
  const new({required this.value, super.key});

  /// Where the fill ends, 0 to 1.
  final double value;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 56,
    child: CustomPaint(
      painter: _SliderTrackPainter(
        value: value,
        setupPalette: context.setupPalette,
      ),
    ),
  );
}

class _SliderTrackPainter extends CustomPainter {
  const new({required this.value, required this.setupPalette});

  final SetupPalette setupPalette;

  final double value;

  @override
  void paint(Canvas canvas, Size size) {
    final at = size.width * value.clamp(0, 1);
    canvas
      ..clipRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12)),
      )
      ..drawRect(Offset.zero & size, Paint()..color = setupPalette.track)
      ..drawRect(
        Rect.fromLTWH(0, 0, at, size.height),
        Paint()..color = setupPalette.trackFill,
      )
      ..drawRect(
        Rect.fromLTWH(at - 2, 0, 4, size.height),
        Paint()..color = setupPalette.ink,
      );
  }

  @override
  bool shouldRepaint(_SliderTrackPainter oldDelegate) =>
      oldDelegate.value != value || oldDelegate.setupPalette != setupPalette;
}

/// A Setup switch: 96 by 52, white with a dark knob on the right when on,
/// dark with a grey knob on the left when off.
class SetupSwitch extends StatelessWidget {
  /// Creates a [SetupSwitch].
  const new({
    required this.on,
    required this.onChanged,
    this.semanticLabel,
    this.autofocus = false,
    super.key,
  });

  /// Whether it is on.
  final bool on;

  /// Whether the encoder starts on it when its page opens.
  final bool autofocus;

  /// Flips it; null shows it as a readout.
  final ValueChanged<bool>? onChanged;

  /// What a screen reader calls it.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final onChanged = this.onChanged;
    return Semantics(
      toggled: on,
      label: semanticLabel,
      excludeSemantics: true,
      child: SetupFocusable(
        autofocus: autofocus,
        onActivate: onChanged == null ? null : () => onChanged(!on),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          width: 96,
          height: 52,
          decoration: BoxDecoration(
            color: on
                ? context.setupPalette.ink
                : context.setupPalette.switchOff,
            borderRadius: BorderRadius.circular(26),
          ),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            alignment: on ? Alignment.centerRight : Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: on
                      ? context.setupPalette.ground
                      : context.setupPalette.knobOff,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A status with its dot: green "Connected", or a dim dot.
class SetupStatus extends StatelessWidget {
  /// Creates a [SetupStatus].
  const new({required this.label, required this.ok, super.key});

  /// The status in words.
  final String label;

  /// Whether the dot is green.
  final bool ok;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(
          color: ok ? context.setupPalette.green : context.setupPalette.knobOff,
          shape: BoxShape.circle,
        ),
      ),
      const SizedBox(width: 10),
      Text(
        label,
        style: TextStyle(
          fontSize: 21,
          color: context.setupPalette.muted,
          height: 1.2,
        ),
      ),
    ],
  );
}

/// Opens a Setup sheet over the page: the page under the band dims, and the
/// sheet [builder] draws (a [SetupSheet]) fades and grows in over 160 ms and
/// out over 120 ms, ease-out; with reduced motion it only fades. A tap on
/// the dimmed page or Escape closes it with null.
Future<T?> showSetupSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
}) => Navigator.of(context).push<T>(
  PageRouteBuilder<T>(
    opaque: false,
    transitionDuration: SetupMorphButton.duration,
    reverseTransitionDuration: const Duration(milliseconds: 120),
    pageBuilder: (context, _, _) => _SetupSheetOverlay(builder: builder),
    transitionsBuilder: (context, animation, _, child) {
      final eased = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOut,
        reverseCurve: Curves.easeOut,
      );
      return FadeTransition(opacity: eased, child: child);
    },
  ),
);

/// The dimmed page under the band, and the sheet over it, a little below the
/// middle of the screen as the boards place it.
class _SetupSheetOverlay extends StatelessWidget {
  const new({required this.builder});

  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) {
    final animation = ModalRoute.of(context)?.animation;
    final still = MediaQuery.disableAnimationsOf(context) || animation == null;
    final sheet = builder(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
      },
      child: Stack(
        children: [
          Positioned.fill(
            top: SetupFrame.bandHeight,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.of(context).maybePop(),
              child: ColoredBox(color: context.setupPalette.scrim),
            ),
          ),
          Padding(
            // The boards centre a sheet at y 556 of 1080, 16 below the
            // middle.
            padding: const EdgeInsets.only(top: 32),
            child: Center(
              child: still
                  ? sheet
                  : ScaleTransition(
                      scale: Tween<double>(begin: 0.96, end: 1).animate(
                        CurvedAnimation(
                          parent: animation,
                          curve: Curves.easeOut,
                          reverseCurve: Curves.easeOut,
                        ),
                      ),
                      child: sheet,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A Setup sheet: [width] wide, radius 24 on the sheet ground with its edge
/// and shadow, inset 44 by 52; the 44 px title, then [children] and the
/// [actions] 28 apart. The first action sits at the start and the rest at
/// the end, as the boards put Cancel and the answer.
///
/// It keeps one size while it is open: give it the content of its largest
/// state.
class SetupSheet extends StatelessWidget {
  /// Creates a [SetupSheet].
  const new({
    required this.title,
    required this.actions,
    this.children = const [],
    this.width = 1100,
    super.key,
  });

  /// The question or the task.
  final String title;

  /// What sits between the title and the actions.
  final List<Widget> children;

  /// The buttons, the dismissive one first.
  final List<Widget> actions;

  /// The sheet's width.
  final double width;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: DefaultTextStyle.merge(
      style: TextStyle(
        fontFamily: SurfaceTheme.displayFont,
        color: context.setupPalette.ink,
      ),
      child: Container(
        width: width,
        padding: const EdgeInsets.symmetric(horizontal: 52, vertical: 44),
        decoration: BoxDecoration(
          color: context.setupPalette.sheet,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: context.setupPalette.sheetEdge, width: 2),
          boxShadow: [
            BoxShadow(
              color: context.setupPalette.sheetShadow,
              offset: const Offset(0, 30),
              blurRadius: 80,
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 44,
                fontWeight: FontWeight.w700,
                color: context.setupPalette.ink,
                height: 1.1,
              ),
            ),
            // The board's empty sub line under the title.
            const SizedBox(height: 8),
            for (final child in children) ...[
              const SizedBox(height: 28),
              child,
            ],
            const SizedBox(height: 28),
            Row(
              children: [
                for (final (i, action) in actions.indexed) ...[
                  if (i == 1)
                    const Spacer()
                  else if (i > 1)
                    const SizedBox(width: 14),
                  action,
                ],
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

/// A small tag beside a row's controls: 18 px capitals on a dark plate.
class SetupChip extends StatelessWidget {
  /// Creates a [SetupChip].
  const new({required this.label, super.key});

  /// The tag's words.
  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    decoration: BoxDecoration(
      color: context.setupPalette.optionChosen,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text(
      label,
      maxLines: 1,
      softWrap: false,
      style: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w800,
        letterSpacing: 1,
        color: context.setupPalette.ink,
        height: 1.2,
      ),
    ),
  );
}
