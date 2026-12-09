import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// Text on the Instruments page: the frame's typeface (Arimo), or the
/// monospace one for a readout, in the frame's text colour unless [color]
/// says otherwise.
class PanelText extends StatelessWidget {
  /// Creates a [PanelText].
  const new(
    this.text, {
    required this.size,
    this.color,
    this.mono = false,
    this.align,
    this.maxLines = 1,
    super.key,
  });

  /// The most lines it wraps to.
  final int maxLines;

  /// The text.
  final String text;

  /// The pen's size.
  final double size;

  /// The colour; the frame's text colour when null.
  final Color? color;

  /// Whether the text is a monospace readout.
  final bool mono;

  /// The alignment.
  final TextAlign? align;

  @override
  Widget build(BuildContext context) => AppText(
    text,
    maxLines: maxLines,
    overflow: TextOverflow.ellipsis,
    textAlign: align,
    style: TextStyle(
      color: color ?? context.surface.frameText,
      fontFamily: mono ? SurfaceTheme.monoFont : SurfaceTheme.frameFont,
      fontSize: size,
      letterSpacing: 0,
      height: 1.15,
    ),
  );
}

/// How a [PanelButton] is filled.
enum PanelButtonTone {
  /// The panel fill with the panel line.
  plain,

  /// The selected fill and line (a chosen option, the primary action).
  selected,

  /// An unselected chip of the instrument strip.
  chip,

  /// No fill, the frame's control line (the card's icon buttons).
  quiet,
}

/// A button on the Instruments page, drawn in the panel colours the pen
/// gives it, with a label, an optional glyph before or after it, or
/// [child] for a richer face.
class PanelButton extends StatelessWidget {
  /// Creates a [PanelButton].
  const new({
    required this.onTap,
    this.width,
    this.height = 64,
    this.label,
    this.icon,
    this.leadingIcon,
    this.trailingIcon,
    this.child,
    this.tone = PanelButtonTone.plain,
    this.fontSize = 24,
    this.radius = 7,
    this.padding = 0,
    this.alignStart = false,
    this.semanticLabel,
    this.selected,
    this.lineColor,
    this.autofocus = false,
    this.focusNode,
    super.key,
  });

  /// The line, when the pen draws one other than [tone]'s.
  final Color? lineColor;

  /// Whether the encoder starts on this button when its dialog opens.
  final bool autofocus;

  /// The node it focuses with, when its owner moves focus to it.
  final FocusNode? focusNode;

  /// The pen's width, or null for the face's width plus [padding].
  final double? width;

  /// The pen's height.
  final double height;

  /// The action; null draws the button disabled.
  final VoidCallback? onTap;

  /// The label.
  final String? label;

  /// A glyph alone, instead of a label.
  final IconData? icon;

  /// A glyph before the label.
  final IconData? leadingIcon;

  /// A glyph after the label.
  final IconData? trailingIcon;

  /// The face, instead of a label.
  final Widget? child;

  /// The fill.
  final PanelButtonTone tone;

  /// The label size.
  final double fontSize;

  /// The corner radius.
  final double radius;

  /// The space at each side of the face.
  final double padding;

  /// Whether the face starts at the left rather than in the middle.
  final bool alignStart;

  /// The accessible name, for a glyph alone.
  final String? semanticLabel;

  /// Whether the button reads as a selected option, when it is one.
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final (fill, line) = switch (tone) {
      PanelButtonTone.plain => (surface.frameControlFill, surface.menuArtLine),
      PanelButtonTone.selected => (
        surface.panelSelectedFill,
        surface.panelSelectedLine,
      ),
      PanelButtonTone.chip => (surface.panelChipFill, surface.panelChipLine),
      PanelButtonTone.quiet => (Colors.transparent, surface.frameControlLine),
    };
    final enabled = onTap != null;
    final foreground = enabled
        ? surface.frameText
        : surface.frameText.withValues(alpha: 0.45);
    final face =
        child ??
        (icon != null
            ? Icon(icon, size: 28, color: foreground)
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (leadingIcon != null) ...[
                    Icon(leadingIcon, size: 28, color: foreground),
                    const SizedBox(width: 16),
                  ],
                  Flexible(
                    child: PanelText(
                      label ?? '',
                      size: fontSize,
                      color: foreground,
                    ),
                  ),
                  if (trailingIcon != null) ...[
                    const SizedBox(width: 12),
                    Icon(trailingIcon, size: 24, color: foreground),
                  ],
                ],
              ));
    return Semantics(
      button: true,
      enabled: enabled,
      selected: selected,
      label: semanticLabel ?? label,
      excludeSemantics: semanticLabel != null || child == null,
      child: LoopFocusable(
        enabled: enabled,
        autofocus: autofocus,
        focusNode: focusNode,
        radius: radius,
        onActivate: onTap ?? () {},
        child: Material(
          color: fill,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radius),
            side: BorderSide(color: lineColor ?? line),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            canRequestFocus: false,
            onTap: onTap,
            child: SizedBox(
              width: width,
              height: height,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: padding),
                child: Align(
                  alignment: alignStart
                      ? Alignment.centerLeft
                      : Alignment.center,
                  child: face,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A panel of the Instruments page: the panel fill with the panel line.
class PanelBox extends StatelessWidget {
  /// Creates a [PanelBox].
  const new({
    required this.width,
    required this.height,
    required this.child,
    this.radius = 8,
    super.key,
  });

  /// The pen's width.
  final double width;

  /// The pen's height.
  final double height;

  /// The content, positioned in the panel.
  final Widget child;

  /// The corner radius.
  final double radius;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: surface.frameControlFill,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: surface.menuArtLine),
      ),
      child: child,
    );
  }
}

/// A row of options in one outlined box (the pen's Hear live segment):
/// the selected one filled, the rest plain text.
class PanelSegment<T> extends StatelessWidget {
  /// Creates a [PanelSegment].
  const new({
    required this.values,
    required this.widths,
    required this.labelOf,
    required this.keyOf,
    required this.selected,
    required this.onSelected,
    this.height = 72,
    super.key,
  });

  /// The box's height, its 4 px inset included.
  final double height;

  /// The options, in order.
  final List<T> values;

  /// Each option's width.
  final List<double> widths;

  /// Each option's label.
  final String Function(T value) labelOf;

  /// Each option's key.
  final Key Function(T value) keyOf;

  /// The selected option.
  final T selected;

  /// Chooses an option.
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: surface.menuArtLine),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < values.length; i++)
            Semantics(
              key: keyOf(values[i]),
              button: true,
              selected: values[i] == selected,
              label: labelOf(values[i]),
              excludeSemantics: true,
              child: LoopFocusable(
                radius: 7,
                onActivate: () => onSelected(values[i]),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onSelected(values[i]),
                  child: Container(
                    width: widths[i],
                    height: height - 8,
                    alignment: Alignment.center,
                    decoration: values[i] == selected
                        ? BoxDecoration(
                            color: surface.panelSelectedFill,
                            borderRadius: BorderRadius.circular(7),
                            border: Border.all(
                              color: surface.panelSelectedLine,
                            ),
                          )
                        : null,
                    child: PanelText(
                      labelOf(values[i]),
                      size: 21,
                      color: values[i] == selected
                          ? surface.panelSelectedText
                          : surface.panelQuiet,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The live sound's level meter: ten upright cells, lit from the left as
/// the level rises.
class PanelMeter extends StatelessWidget {
  /// Creates a [PanelMeter].
  const new({required this.level, required this.semanticLabel, super.key});

  /// The peak, `0..1`.
  final double level;

  /// The accessible name.
  final String semanticLabel;

  /// How many cells the pen draws.
  static const int cells = 10;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final lit = (level.clamp(0.0, 1.0) * cells).ceil();
    return Semantics(
      label: semanticLabel,
      value: '${(level.clamp(0.0, 1.0) * 100).round()}%',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < cells; i++)
            Padding(
              padding: EdgeInsets.only(left: i == 0 ? 0 : 3),
              child: SizedBox(
                width: 6,
                height: 54,
                child: ColoredBox(
                  color: i < lit
                      ? surface.panelSliderFill
                      : surface.panelMeterCell,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A number field of the controller editors (pens `kole9` and `t00H3H`):
/// the value in a dark box. Enter, a tap or the encoder's press opens a
/// draft; the encoder's turn or the arrows step it, digits type it;
/// Enter or the press commits it through [onCommit], Escape or leaving
/// the field drops it. The draft stays within [min] and [max].
class PanelNumberField extends StatefulWidget {
  /// Creates a [PanelNumberField].
  const new({
    required this.value,
    required this.min,
    required this.max,
    required this.onCommit,
    required this.semanticLabel,
    this.width = 358,
    this.display,
    this.trailingIcon,
    super.key,
  });

  /// The committed value.
  final int value;

  /// The lowest value.
  final int min;

  /// The highest value.
  final int max;

  /// Commits a draft.
  final ValueChanged<int> onCommit;

  /// The field's accessible name.
  final String semanticLabel;

  /// The pen's width.
  final double width;

  /// The text a value reads as, when not its number.
  final String Function(int value)? display;

  /// A glyph at the right end (the channel field's chevron).
  final IconData? trailingIcon;

  @override
  State<PanelNumberField> createState() => _PanelNumberFieldState();
}

class _PanelNumberFieldState extends State<PanelNumberField> {
  final _focus = FocusNode();
  int? _draft;

  /// Whether the next digit starts the number over.
  bool _fresh = true;

  @override
  void didUpdateWidget(PanelNumberField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A value committed from outside the field (a stepper's minus or plus)
    // replaces an open draft, which would otherwise commit the old number.
    if (oldWidget.value != widget.value && _draft != null) _draft = null;
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _press() {
    final draft = _draft;
    if (draft == null) {
      setState(() {
        _draft = widget.value;
        _fresh = true;
      });
    } else {
      setState(() => _draft = null);
      widget.onCommit(draft);
    }
  }

  void _step(int delta) {
    final draft = _draft;
    if (draft == null) return;
    setState(() {
      _draft = (draft + delta).clamp(widget.min, widget.max);
      _fresh = true;
    });
  }

  void _type(int digit) {
    final draft = _draft ?? widget.value;
    final typed = _fresh ? digit : draft * 10 + digit;
    setState(() {
      _draft = typed > widget.max ? digit.clamp(widget.min, widget.max) : typed;
      _fresh = false;
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent) _press();
      return KeyEventResult.handled;
    }
    if (_draft == null) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.escape) {
      setState(() => _draft = null);
      return KeyEventResult.handled;
    }
    final digit = int.tryParse(key.keyLabel);
    if (digit != null && key.keyLabel.length == 1) {
      _type(digit);
      return KeyEventResult.handled;
    }
    final delta = switch (key) {
      LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowUp => 1,
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowDown => -1,
      _ => 0,
    };
    if (delta == 0) return KeyEventResult.ignored;
    _step(delta);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final drafting = _draft != null;
    final shown = _draft ?? widget.value;
    final text = widget.display?.call(shown) ?? '$shown';
    return Semantics(
      textField: true,
      label: widget.semanticLabel,
      value: text,
      onTap: _press,
      child: Actions(
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _press();
              return null;
            },
          ),
          EncoderTurnIntent: EncoderDraftAction(
            isDrafting: () => _draft != null,
            onTurn: _step,
          ),
        },
        child: Focus(
          focusNode: _focus,
          onKeyEvent: _onKey,
          onFocusChange: (focused) {
            if (!focused && _draft != null) setState(() => _draft = null);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              _focus.requestFocus();
              if (_draft == null) _press();
            },
            child: ListenableBuilder(
              listenable: _focus,
              builder: (context, _) => Container(
                width: widget.width,
                height: 64,
                padding: const EdgeInsets.only(left: 17, right: 15),
                decoration: BoxDecoration(
                  color: drafting
                      ? surface.panelSelectedFill
                      : surface.panelChipFill,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: drafting
                        ? surface.panelSelectedLine
                        : surface.menuArtLine,
                  ),
                ),
                foregroundDecoration: _focus.hasFocus
                    ? BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: surface.encoderFocus,
                          width: 3,
                        ),
                      )
                    : null,
                child: Row(
                  children: [
                    Expanded(child: PanelText(text, size: 23)),
                    if (widget.trailingIcon != null)
                      Icon(
                        widget.trailingIcon,
                        size: 18,
                        color: surface.frameText,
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

/// A [PanelNumberField] between minus and plus, for touch (pens `kole9`
/// and `t00H3H`): each commits [value] one lower or higher through
/// [onCommit], and is off at [lowest] or [highest]. The field's own
/// entry, the encoder and the keys, is unchanged.
class PanelNumberStepper extends StatelessWidget {
  /// Creates a [PanelNumberStepper] around [child].
  const new({
    required this.value,
    required this.lowest,
    required this.highest,
    required this.onCommit,
    required this.semanticLabel,
    required this.child,
    super.key,
  });

  /// The width of minus and of plus.
  static const buttonWidth = 48.0;

  /// The space between each button and the field.
  static const gap = 8.0;

  /// The committed value.
  final int value;

  /// The value at which minus is off.
  final int lowest;

  /// The value at which plus is off.
  final int highest;

  /// Commits the stepped value.
  final ValueChanged<int> onCommit;

  /// The field's accessible name, which each button's name follows.
  final String semanticLabel;

  /// The number field.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PanelButton(
          key: const Key('panel_step_down'),
          width: buttonWidth,
          tone: PanelButtonTone.quiet,
          icon: LucideIcons.minus,
          semanticLabel: '$semanticLabel, ${l10n.instrumentsStepDown}',
          onTap: value > lowest ? () => onCommit(value - 1) : null,
        ),
        const SizedBox(width: gap),
        child,
        const SizedBox(width: gap),
        PanelButton(
          key: const Key('panel_step_up'),
          width: buttonWidth,
          tone: PanelButtonTone.quiet,
          icon: LucideIcons.plus,
          semanticLabel: '$semanticLabel, ${l10n.instrumentsStepUp}',
          onTap: value < highest ? () => onCommit(value + 1) : null,
        ),
      ],
    );
  }
}
