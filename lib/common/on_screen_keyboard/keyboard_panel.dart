import 'package:material_ui/material_ui.dart';
import 'package:segno/common/focus_ring.dart';
import 'package:segno/common/knob_target.dart';
import 'package:segno/common/svg_path.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// Raises a keyboard panel built by [builder], docked to the bottom edge
/// over the dimmed screen (the Keyboard boards). A touch outside the panel
/// puts it away, as Cancel does.
Future<T?> showKeyboardPanel<T>(
  BuildContext context, {
  required WidgetBuilder builder,
}) => showModalBottomSheet<T>(
  context: context,
  barrierColor: context.setupPalette.keyboardScrim,
  enableDrag: false,
  backgroundColor: Colors.transparent,
  elevation: 0,
  // Material caps a bottom sheet at 640 wide; the panel sets its own width.
  constraints: const BoxConstraints(),
  isScrollControlled: true,
  // The sheet is only as big as the panel, so a touch anywhere else lands
  // on the scrim and puts the panel away.
  builder: (context) => Align(
    widthFactor: 1,
    heightFactor: 1,
    // A window shorter than the panel (a desktop build) scrolls it.
    child: SingleChildScrollView(child: builder(context)),
  ),
);

/// The keyboard panel: [title] and Cancel over the [field], the line under
/// it, and the [keys]. 1440 wide for the letters, as the boards draw it;
/// the number pad's panel is [padWidth].
///
/// The line under the field keeps its room while it is empty, so the panel
/// keeps one size when a message comes and goes.
class KeyboardPanel extends StatelessWidget {
  /// Creates a [KeyboardPanel].
  const new({
    required this.title,
    required this.field,
    required this.keys,
    required this.onCancel,
    this.subtitle,
    this.note,
    this.noteColor,
    this.noteKey,
    this.cancelKey = const Key('keyboard_cancel'),
    this.width = textWidth,
    super.key,
  });

  /// The panel's width over the letters.
  static const double textWidth = 1440;

  /// The panel's width over the number pad: three 150 keys, two gaps and
  /// the panel's insets.
  static const double padWidth = 3 * 150 + 2 * 10 + 2 * 24;

  /// What is being typed.
  final String title;

  /// Which thing it names, after the title in the muted ink.
  final String? subtitle;

  /// The field the keys type into.
  final Widget field;

  /// The line under the field: what the entry is for, or why it was refused.
  final String? note;

  /// The note's colour, or null for a hint's faint one.
  final Color? noteColor;

  /// The note's key, for tests.
  final Key? noteKey;

  /// The keys.
  final Widget keys;

  /// Puts the panel away without an answer.
  final VoidCallback onCancel;

  /// Cancel's key, for tests.
  final Key cancelKey;

  /// The panel's width.
  final double width;

  @override
  Widget build(BuildContext context) {
    final subtitle = this.subtitle;
    return Material(
      type: MaterialType.transparency,
      child: DefaultTextStyle.merge(
        style: TextStyle(
          fontFamily: SurfaceTheme.displayFont,
          color: context.setupPalette.ink,
        ),
        child: Container(
          width: width,
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: context.setupPalette.sheet,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
            border: Border(
              top: BorderSide(color: context.setupPalette.sheetEdge, width: 2),
              left: BorderSide(color: context.setupPalette.sheetEdge, width: 2),
              right: BorderSide(
                color: context.setupPalette.sheetEdge,
                width: 2,
              ),
            ),
            boxShadow: [
              BoxShadow(
                color: context.setupPalette.sheetShadow,
                offset: const Offset(0, -20),
                blurRadius: 60,
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Flexible(
                    flex: subtitle == null ? 1 : 0,
                    fit: subtitle == null ? FlexFit.tight : FlexFit.loose,
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                      ),
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 30,
                          color: context.setupPalette.muted,
                          height: 1.2,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 16),
                  _CancelText(key: cancelKey, onTap: onCancel),
                ],
              ),
              const SizedBox(height: 20),
              field,
              const SizedBox(height: 10),
              SizedBox(
                // One line of the note, at the text size in use.
                height: MediaQuery.textScalerOf(context).scale(20) * 1.2,
                child: note == null
                    ? null
                    : Semantics(
                        liveRegion:
                            noteColor != null &&
                            noteColor != context.setupPalette.faint,
                        child: Text(
                          note!,
                          key: noteKey,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 20,
                            color: noteColor ?? context.setupPalette.faint,
                            height: 1.2,
                          ),
                        ),
                      ),
              ),
              const SizedBox(height: 20),
              keys,
            ],
          ),
        ),
      ),
    );
  }
}

/// The panel's Cancel: muted words, dimmed at once under a finger and back
/// over 150 ms.
class _CancelText extends StatefulWidget {
  const new({required this.onTap, super.key});

  final VoidCallback onTap;

  @override
  State<_CancelText> createState() => _CancelTextState();
}

class _CancelTextState extends State<_CancelText> {
  bool _pressed = false;

  void _press(bool pressed) {
    if (_pressed != pressed) setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: KnobTarget(
      gap: const EdgeInsets.symmetric(horizontal: 9),
      onPress: widget.onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _press(true),
        onTapUp: (_) => _press(false),
        onTapCancel: () => _press(false),
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: AnimatedOpacity(
            opacity: _pressed ? 0.4 : 1,
            duration: _pressed
                ? Duration.zero
                : const Duration(milliseconds: 150),
            child: Text(
              context.l10n.cancel,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w600,
                color: context.setupPalette.muted,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// What the panel's keys are typing: 88 high, a 2 px edge in the ink (red
/// while the entry is refused), the text at 40 with a caret after it, and
/// at the end a clear button or, for a password, the eye that shows it.
class KeyboardField extends StatelessWidget {
  /// Creates a [KeyboardField].
  const new({
    required this.text,
    required this.label,
    this.textKey,
    this.masked = false,
    this.refused = false,
    this.onClear,
    this.onReveal,
    super.key,
  });

  /// What has been typed.
  final String text;

  /// The field's announced name.
  final String label;

  /// The typed text's key, for tests.
  final Key? textKey;

  /// Whether the text shows as dots.
  final bool masked;

  /// Whether the entry was refused.
  final bool refused;

  /// Empties the field; null draws no clear button.
  final VoidCallback? onClear;

  /// Shows or hides a password; null draws no eye. Given, it replaces the
  /// clear button.
  final VoidCallback? onReveal;

  @override
  Widget build(BuildContext context) {
    final onReveal = this.onReveal;
    final onClear = this.onClear;
    return Semantics(
      textField: true,
      label: label,
      value: masked ? null : text,
      child: Container(
        height: 88,
        padding: const EdgeInsets.only(left: 22, right: 20),
        decoration: BoxDecoration(
          color: context.setupPalette.fieldGround,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: refused
                ? context.setupPalette.red
                : context.setupPalette.ink,
            width: 2,
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      masked ? '•' * text.characters.length : text,
                      key: textKey,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 40,
                        fontWeight: FontWeight.w600,
                        letterSpacing: masked ? 6 : 0,
                        height: 1.2,
                      ),
                    ),
                  ),
                  Container(
                    width: 3,
                    height: 46,
                    margin: const EdgeInsets.only(left: 2),
                    color: context.setupPalette.ink,
                  ),
                ],
              ),
            ),
            if (onReveal != null)
              _FieldButton(
                key: const Key('keyboard_reveal'),
                semanticLabel: masked
                    ? context.l10n.networkPasswordShow
                    : context.l10n.networkPasswordHide,
                onTap: onReveal,
                child: CustomPaint(
                  size: const Size.square(36),
                  painter: _LinePainter(
                    d: masked ? _eye : '$_eye$_eyeSlash',
                    stroke: 2,
                    setupPalette: context.setupPalette,
                  ),
                ),
              )
            else if (onClear != null && text.isNotEmpty)
              _FieldButton(
                key: const Key('keyboard_clear'),
                semanticLabel: context.l10n.keyboardClear,
                onTap: onClear,
                // The button goes with the text, so the knob moves on to the
                // keys first.
                onPress: () {
                  FocusManager.instance.primaryFocus?.nextFocus();
                  onClear();
                },
                child: Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: context.setupPalette.sheetEdge,
                    shape: BoxShape.circle,
                  ),
                  child: CustomPaint(
                    size: const Size.square(22),
                    painter: _LinePainter(
                      d: 'M6 6l12 12M18 6L6 18',
                      stroke: 2.5,
                      setupPalette: context.setupPalette,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  static const _eye =
      'M2 12A11 11 0 0 1 22 12A11 11 0 0 1 2 12z '
      'M15 12a3 3 0 1 1-6 0 3 3 0 0 1 6 0z';
  static const _eyeSlash = 'M3 3l18 18';
}

/// A 64 square target at the field's end, dimmed at once under a finger.
class _FieldButton extends StatefulWidget {
  const new({
    required this.semanticLabel,
    required this.onTap,
    required this.child,
    this.onPress,
    super.key,
  });

  final String semanticLabel;
  final VoidCallback onTap;

  /// What a press of the knob does; [onTap] when null.
  final VoidCallback? onPress;
  final Widget child;

  @override
  State<_FieldButton> createState() => _FieldButtonState();
}

class _FieldButtonState extends State<_FieldButton> {
  bool _pressed = false;

  void _press(bool pressed) {
    if (_pressed != pressed) setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.semanticLabel,
    excludeSemantics: true,
    child: KnobTarget(
      gap: FocusRing.inside,
      onPress: widget.onPress ?? widget.onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _press(true),
        onTapUp: (_) => _press(false),
        onTapCancel: () => _press(false),
        onTap: widget.onTap,
        child: SizedBox.square(
          dimension: 64,
          child: Center(
            child: AnimatedOpacity(
              opacity: _pressed ? 0.4 : 1,
              duration: _pressed
                  ? Duration.zero
                  : const Duration(milliseconds: 150),
              child: widget.child,
            ),
          ),
        ),
      ),
    ),
  );
}

class _LinePainter extends CustomPainter {
  const new({
    required this.d,
    required this.stroke,
    required this.setupPalette,
  });

  final SetupPalette setupPalette;

  final String d;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..scale(size.width / 24, size.height / 24)
      ..drawPath(
        svgPath(d),
        Paint()
          ..color = setupPalette.muted
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
  }

  @override
  bool shouldRepaint(_LinePainter oldDelegate) =>
      oldDelegate.d != d ||
      oldDelegate.stroke != stroke ||
      oldDelegate.setupPalette != setupPalette;
}
