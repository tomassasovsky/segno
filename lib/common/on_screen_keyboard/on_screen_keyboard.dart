import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/svg_path.dart';
import 'package:segno/theme/theme.dart';

/// Which key layout the on-screen keyboard offers.
enum OnScreenKeyboardLayout {
  /// Full QWERTY with a symbols layer.
  text,

  /// A compact numeric pad, for fields that only accept numbers.
  numeric,
}

/// The three positions of the shift key.
///
/// A single tap arms [oneShot] immediately — the next character is uppercase
/// and the key falls back to [off], so arming stays responsive. A *quick*
/// second tap (a double-tap, within [_OnScreenKeyboardState._lockWindow])
/// promotes the arm to [locked], a caps-lock that holds every character
/// uppercase; a later, deliberate second tap instead toggles the arm back
/// [off]. A tap while [locked] releases to [off]. This is the iOS caps-lock
/// idiom: single-tap to shift, double-tap to lock.
enum _ShiftState {
  /// Lowercase.
  off,

  /// The next character is uppercase, then reverts to [off].
  oneShot,

  /// Every character stays uppercase until shift is tapped again.
  locked,
}

/// Picks the layout a field's [TextInputType] calls for.
///
/// Anything numeric gets the pad; everything else — including passwords, which
/// are ordinary text behind the masking — gets QWERTY.
OnScreenKeyboardLayout layoutForInputType(TextInputType? type) {
  if (type == TextInputType.number ||
      type == TextInputType.phone ||
      type == const TextInputType.numberWithOptions(decimal: true)) {
    return OnScreenKeyboardLayout.numeric;
  }
  return OnScreenKeyboardLayout.text;
}

/// The console's on-screen keyboard, as the Keyboard boards draw it: a pure
/// key surface that reports presses and holds no text state of its own.
///
/// Deliberately dumb — every edit is applied by the host against the focused
/// field's controller, so this widget never has to know what is being typed
/// into, and a field's own formatters and validators still run.
///
/// Keys are 88 high with 10 between them. The letters share ten units across
/// the width; shift, delete and 123 take one and a half, space five and a
/// half, the action two. The action key is the only white key and says what
/// it does.
class OnScreenKeyboard extends StatefulWidget {
  /// Creates an [OnScreenKeyboard].
  const new({
    required this.layout,
    required this.onKey,
    required this.onBackspace,
    required this.onDone,
    this.doneLabel,
    this.showNumberRow = false,
    this.capsLock = false,
    super.key,
  });

  /// Which key set to draw.
  final OnScreenKeyboardLayout layout;

  /// Called with the character a pressed key produces.
  final ValueChanged<String> onKey;

  /// Called when the delete key is pressed.
  final VoidCallback onBackspace;

  /// Called when the user is finished with the field.
  final VoidCallback onDone;

  /// Caption for the action key. Defaults to a generic "done".
  ///
  /// A key that says what it *does* — "Connect" over a Wi-Fi password — is
  /// worth more than a generic one on a surface with no other affordance to
  /// read.
  final String? doneLabel;

  /// Whether to draw a digit row above the letters: a password's.
  final bool showNumberRow;

  /// Whether the keys open with caps locked, as a track name does.
  final bool capsLock;

  /// The keys' height: big enough to hit standing, with one hand.
  static const double standardKeyHeight = 88;

  /// The gap between two keys, across and down. The keyboard's outer keys
  /// sit on its own edges, so a panel lines them up with the field above.
  static const double keyGap = 10;

  /// The keyboard's height for [rows] rows of keys.
  static double heightOf(int rows) =>
      rows * standardKeyHeight + (rows - 1) * keyGap;

  @override
  State<OnScreenKeyboard> createState() => _OnScreenKeyboardState();
}

class _OnScreenKeyboardState extends State<OnScreenKeyboard> {
  late _ShiftState _shift = widget.capsLock
      ? _ShiftState.locked
      : _ShiftState.off;
  bool _symbols = false;

  /// Whether the next character should come out uppercase — true for both the
  /// armed one-shot and the latched caps-lock.
  bool get _uppercase => _shift != _ShiftState.off;

  /// How close the second Shift tap must fall to the first to lock rather than
  /// toggle off — the double-tap window.
  static const _lockWindow = Duration(milliseconds: 300);

  /// When Shift was last tapped, read through `package:clock` so widget tests'
  /// fake clock drives the double-tap window instead of the wall clock. Only
  /// ever consulted while [_ShiftState.oneShot], where it holds the timestamp
  /// of the very tap that armed it — so it can never be stale.
  DateTime? _lastShiftTap;

  /// Handles a Shift press. Manual double-tap detection, deliberately not
  /// `GestureDetector.onDoubleTap`: that recognizer holds the first tap back to
  /// see whether a second follows, which would make arming lag. Here the single
  /// tap arms instantly and a quick second tap upgrades it to a lock.
  void _onShiftTap() {
    final now = clock.now();
    final since = _lastShiftTap == null ? null : now.difference(_lastShiftTap!);
    _lastShiftTap = now;
    setState(() {
      _shift = switch (_shift) {
        // First tap: arm immediately.
        _ShiftState.off => _ShiftState.oneShot,
        // A quick second tap latches; a slow one is a deliberate toggle off.
        _ShiftState.oneShot =>
          (since != null && since <= _lockWindow)
              ? _ShiftState.locked
              : _ShiftState.off,
        // A tap while locked releases.
        _ShiftState.locked => _ShiftState.off,
      };
    });
  }

  static const _row1 = 'qwertyuiop';
  static const _row2 = 'asdfghjkl';
  static const _row3 = 'zxcvbnm';
  static const _symRow1 = '1234567890';
  static const _symRow2 = r'-/:;()$&@"';
  static const _symRow3 = ".,?!'";
  static const _symRow3Wide = ".,?!'+=_";
  static const _symRow4 = r'#%*[]{}\|';

  void _tap(String key) {
    unawaited(HapticFeedback.selectionClick());
    widget.onKey(_uppercase ? key.toUpperCase() : key);
    // A one-shot shift spends itself on the next character, like every phone
    // keyboard: holding it down is not an option when the other hand is on an
    // instrument. Caps-lock holds until the key is tapped again.
    if (_shift == _ShiftState.oneShot) {
      setState(() => _shift = _ShiftState.off);
    }
  }

  void _switchLayer() => setState(() {
    _symbols = !_symbols;
    // A one-shot shift is spent by the layer change; a caps-lock persists,
    // so returning to the letters keeps the latch the performer set.
    if (_shift == _ShiftState.oneShot) _shift = _ShiftState.off;
  });

  @override
  Widget build(BuildContext context) {
    final done = widget.doneLabel ?? 'done';
    if (widget.layout == OnScreenKeyboardLayout.numeric) {
      return _NumericPad(
        doneLabel: done,
        onKey: _tap,
        onBackspace: widget.onBackspace,
        onDone: widget.onDone,
      );
    }
    // With the digit row drawn above the letters, the symbols layer no longer
    // has to spend its first row on digits, and gains a punctuation row
    // instead.
    final upper = _symbols
        ? (widget.showNumberRow
              ? [_symRow2, _symRow3Wide]
              : [_symRow1, _symRow2])
        : [_row1, _row2];
    final third = _symbols
        ? (widget.showNumberRow ? _symRow4 : _symRow3)
        : _row3;
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = OnScreenKeyboard.keyGap;
        // Ten letter keys and their nine gaps fill the width.
        final unit = (constraints.maxWidth - 9 * gap) / 10;
        double span(double units) => unit * units + gap * (units - 1);
        return Column(
          mainAxisSize: MainAxisSize.min,
          spacing: gap,
          children: [
            if (widget.showNumberRow)
              _KeyRow(keys: _symRow1, uppercase: false, indent: 0, onTap: _tap),
            for (final row in upper)
              _KeyRow(
                keys: row,
                uppercase: _uppercase,
                // A nine-key row sits half a key in, as the board's second
                // row does.
                indent: row.length == 9 ? (unit + gap) / 2 : 0,
                onTap: _tap,
              ),
            Row(
              spacing: gap,
              children: [
                SizedBox(
                  width: span(1.5),
                  child: _symbols
                      ? const SizedBox(
                          height: OnScreenKeyboard.standardKeyHeight,
                        )
                      : _KeyCap(
                          key: const Key('keyboard_shift'),
                          kind: _shift == _ShiftState.off
                              ? _KeyKind.modifier
                              : _KeyKind.on,
                          semanticLabel: _shift == _ShiftState.locked
                              ? 'Caps lock'
                              : 'Shift',
                          onPressed: _onShiftTap,
                          child: _ShiftGlyph(shift: _shift),
                        ),
                ),
                for (final k in third.split(''))
                  Expanded(
                    child: _CharKey(
                      value: k,
                      display: _uppercase ? k.toUpperCase() : k,
                      onTap: _tap,
                    ),
                  ),
                SizedBox(
                  width: span(1.5),
                  child: _KeyCap(
                    key: const Key('keyboard_backspace'),
                    kind: _KeyKind.modifier,
                    semanticLabel: 'Delete',
                    onPressed: widget.onBackspace,
                    child: const _Glyph(_backspacePath),
                  ),
                ),
              ],
            ),
            Row(
              spacing: gap,
              children: [
                SizedBox(
                  width: span(1.5),
                  child: _KeyCap(
                    key: const Key('keyboard_layer'),
                    kind: _KeyKind.modifier,
                    onPressed: _switchLayer,
                    child: _Label(_symbols ? 'ABC' : '123', size: 26),
                  ),
                ),
                SizedBox(
                  width: span(5.5),
                  child: _KeyCap(
                    key: const Key('keyboard_space'),
                    kind: _KeyKind.char,
                    semanticLabel: 'Space',
                    onPressed: () => _tap(' '),
                    child: const SizedBox.shrink(),
                  ),
                ),
                Expanded(
                  child: _CharKey(value: '.', display: '.', onTap: _tap),
                ),
                SizedBox(
                  width: span(2),
                  child: _KeyCap(
                    key: const Key('keyboard_action'),
                    kind: _KeyKind.action,
                    onPressed: widget.onDone,
                    child: _Label(done, size: 28),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// The number pad: three columns of digits, the point and delete under
/// them, and the action key across the bottom.
class _NumericPad extends StatelessWidget {
  const new({
    required this.doneLabel,
    required this.onKey,
    required this.onBackspace,
    required this.onDone,
  });

  final String doneLabel;
  final ValueChanged<String> onKey;
  final VoidCallback onBackspace;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    spacing: OnScreenKeyboard.keyGap,
    children: [
      for (final row in const ['123', '456', '789'])
        Row(
          spacing: OnScreenKeyboard.keyGap,
          children: [
            for (final k in row.split(''))
              Expanded(
                child: _CharKey(value: k, display: k, size: 38, onTap: onKey),
              ),
          ],
        ),
      Row(
        spacing: OnScreenKeyboard.keyGap,
        children: [
          Expanded(
            child: _KeyCap(
              key: const Key('keyboard_point'),
              kind: _KeyKind.modifier,
              onPressed: () => onKey('.'),
              child: const _Label('.', size: 30),
            ),
          ),
          Expanded(
            child: _CharKey(value: '0', display: '0', size: 38, onTap: onKey),
          ),
          Expanded(
            child: _KeyCap(
              key: const Key('keyboard_backspace'),
              kind: _KeyKind.modifier,
              semanticLabel: 'Delete',
              onPressed: onBackspace,
              child: const _Glyph(_backspacePath),
            ),
          ),
        ],
      ),
      _KeyCap(
        key: const Key('keyboard_action'),
        kind: _KeyKind.action,
        onPressed: onDone,
        child: _Label(doneLabel, size: 28),
      ),
    ],
  );
}

/// A row of character keys sharing the width, [indent] in from each side.
class _KeyRow extends StatelessWidget {
  const new({
    required this.keys,
    required this.uppercase,
    required this.indent,
    required this.onTap,
  });

  final String keys;
  final bool uppercase;
  final double indent;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(horizontal: indent),
    child: Row(
      spacing: OnScreenKeyboard.keyGap,
      children: [
        for (final k in keys.split(''))
          Expanded(
            child: _CharKey(
              value: k,
              display: uppercase ? k.toUpperCase() : k,
              onTap: onTap,
            ),
          ),
      ],
    ),
  );
}

/// A key that types [value], showing [display].
class _CharKey extends StatelessWidget {
  const new({
    required this.value,
    required this.display,
    required this.onTap,
    this.size = 34,
  });

  final String value;
  final String display;
  final ValueChanged<String> onTap;
  final double size;

  @override
  Widget build(BuildContext context) => _KeyCap(
    kind: _KeyKind.char,
    onPressed: () => onTap(value),
    child: _Label(display, size: size),
  );
}

/// What a key is, which sets its ground and its ink.
enum _KeyKind {
  /// Types a character.
  char,

  /// Changes how typing works: shift off, delete, 123, the pad's point.
  modifier,

  /// Shift while it is on.
  on,

  /// The action key, the only white one.
  action,
}

/// One key: 88 high, radius 12, its ground by [kind]. A touch shows at once,
/// the content dimmed to 40 %, and eases back over 150 ms when the finger
/// lifts; there is no ripple.
class _KeyCap extends StatefulWidget {
  const new({
    required this.kind,
    required this.onPressed,
    required this.child,
    this.semanticLabel,
    super.key,
  });

  final _KeyKind kind;
  final VoidCallback onPressed;
  final Widget child;
  final String? semanticLabel;

  @override
  State<_KeyCap> createState() => _KeyCapState();
}

class _KeyCapState extends State<_KeyCap> {
  bool _pressed = false;

  void _press(bool pressed) {
    if (_pressed != pressed) setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) {
    final (ground, ink, weight) = switch (widget.kind) {
      _KeyKind.char => (
        context.setupPalette.keyChar,
        context.setupPalette.ink,
        FontWeight.w500,
      ),
      _KeyKind.modifier => (
        context.setupPalette.keyMod,
        context.setupPalette.muted,
        FontWeight.w600,
      ),
      _KeyKind.on => (
        context.setupPalette.trackFill,
        context.setupPalette.ink,
        FontWeight.w600,
      ),
      _KeyKind.action => (
        context.setupPalette.ink,
        context.setupPalette.ground,
        FontWeight.w700,
      ),
    };
    return Semantics(
      button: true,
      label: widget.semanticLabel,
      excludeSemantics: widget.semanticLabel != null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _press(true),
        onTapUp: (_) => _press(false),
        onTapCancel: () => _press(false),
        onTap: widget.onPressed,
        child: Container(
          height: OnScreenKeyboard.standardKeyHeight,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: ground,
            borderRadius: BorderRadius.circular(12),
          ),
          child: AnimatedOpacity(
            opacity: _pressed ? 0.4 : 1,
            duration: _pressed
                ? Duration.zero
                : const Duration(milliseconds: 150),
            curve: Curves.easeOut,
            child: IconTheme.merge(
              data: IconThemeData(color: ink),
              child: DefaultTextStyle.merge(
                style: TextStyle(
                  fontFamily: SurfaceTheme.displayFont,
                  color: ink,
                  fontWeight: weight,
                ),
                child: widget.child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A key's label at [size].
class _Label extends StatelessWidget {
  const new(this.text, {required this.size});

  final String text;
  final double size;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        text,
        maxLines: 1,
        style: TextStyle(fontSize: size, height: 1.2),
      ),
    ),
  );
}

/// The board's delete glyph, in 24 units.
const _backspacePath = 'M10 5h11v14H10l-7-7zM18 9l-6 6M12 9l6 6';

/// The board's shift arrow, in 24 units.
const _shiftPath = 'M12 3L3 12h5v8h8v-8h5z';

/// A 34 px line glyph in the key's ink.
class _Glyph extends StatelessWidget {
  const new(this.d, {this.filled = false});

  final String d;
  final bool filled;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(34),
    painter: _GlyphPainter(
      d: d,
      filled: filled,
      color: IconTheme.of(context).color ?? context.setupPalette.ink,
    ),
  );
}

/// Shift: an outline arrow off, filled on, and a bar under the filled arrow
/// while caps are locked.
class _ShiftGlyph extends StatelessWidget {
  const new({required this.shift});

  final _ShiftState shift;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      _Glyph(_shiftPath, filled: shift != _ShiftState.off),
      if (shift == _ShiftState.locked) ...[
        const SizedBox(height: 4),
        Container(
          key: const Key('keyboard_caps_bar'),
          width: 22,
          height: 3,
          decoration: BoxDecoration(
            color: IconTheme.of(context).color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ],
    ],
  );
}

class _GlyphPainter extends CustomPainter {
  const new({required this.d, required this.filled, required this.color});

  final String d;
  final bool filled;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final path = svgPath(d);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    if (filled) {
      canvas.drawPath(path, Paint()..color = color);
    }
    canvas.drawPath(path, line);
  }

  @override
  bool shouldRepaint(_GlyphPainter oldDelegate) =>
      oldDelegate.d != d ||
      oldDelegate.filled != filled ||
      oldDelegate.color != color;
}
