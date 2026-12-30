import 'dart:async';
import 'dart:math' as math;

import 'package:companion_ui/src/widgets/focus_ring.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Turns a value under a finger. The fader, the sliders and the knob are made
/// of it, and so is anything else that is turned.
///
/// A drag is relative: the value goes on from where it was and never jumps to
/// the finger. What a finger does is one gesture: [onStart], any number of
/// [onChanged], [onEnd]. A double tap, a held arrow key and a screen reader go
/// through the same three calls. The control draws the [value] it is given and
/// nothing else, so it stands still when its owner takes no more changes.
class CompanionDrag extends StatefulWidget {
  /// Creates a [CompanionDrag].
  const new({
    required this.axis,
    required this.value,
    required this.label,
    required this.text,
    required this.onChanged,
    required this.builder,
    this.textAt,
    this.onStart,
    this.onEnd,
    this.resetValue,
    this.steps,
    this.snap,
    this.radius = 8,
    this.lead = 0,
    this.isFinerBeside = false,
    super.key,
  });

  /// Along which a finger turns it: up, or to the right.
  final Axis axis;

  /// Where it is now, 0 to 1.
  final double value;

  /// What a screen reader calls it.
  final String label;

  /// The value as it is written.
  final String text;

  /// What another value would be written as, for a screen reader. In percent
  /// when null.
  final String Function(double value)? textAt;

  /// A gesture begins.
  final VoidCallback? onStart;

  /// The gesture turned it to this value, 0 to 1. Null when it cannot be
  /// turned now.
  final ValueChanged<double>? onChanged;

  /// The gesture is over. It is called after the frame when the control went
  /// away in the middle of one.
  final VoidCallback? onEnd;

  /// What a double tap sets it to. Null when it has no such value.
  final double? resetValue;

  /// The choices it stops at, evenly from 0 to 1. Null when it has none.
  final int? steps;

  /// Moves a value a finger is near to where it belongs, such as the middle.
  /// The keys and a screen reader step past it.
  final double Function(double value)? snap;

  /// Its corner, for the ring of the keyboard.
  final double radius;

  /// How much of its length along [axis] is no way for the value, such as the
  /// text over a fader.
  final double lead;

  /// Whether a finger far beside where it began turns it finer. Not for what
  /// has to stay under the finger, such as a line on a picture.
  final bool isFinerBeside;

  /// Draws it. `held` is true while a finger is on it or a key turns it.
  final Widget Function(BuildContext context, {required bool held}) builder;

  @override
  State<CompanionDrag> createState() => _CompanionDragState();
}

enum _Hand { finger, key }

class _CompanionDragState extends State<CompanionDrag> {
  static const Duration _doubleTap = Duration(milliseconds: 300);
  static const DeviceGestureSettings _slop = DeviceGestureSettings(
    touchSlop: 4,
  );
  static const double _keyStep = .02;

  /// A finger that is further than this beside where it began turns it finer,
  /// by half at [_finerBy] more.
  static const double _finerFrom = 70;
  static const double _finerBy = 60;

  /// Fifty swipes from one end to the other are too many.
  static const double _readerStep = .05;

  final FocusNode _node = FocusNode(debugLabel: 'CompanionDrag');

  /// What turns it now, or null between two gestures.
  _Hand? _hand;

  /// Where the finger has it. It goes past the ends, and has to come back
  /// before the value moves again.
  double _at = 0;

  /// The last value that was told.
  double _told = 0;

  /// Whether a finger is on it, also before it turns anything.
  bool _touched = false;

  /// Where that finger began.
  Offset _from = Offset.zero;

  int _fingers = 0;

  /// The first of the fingers that are down, and where it came down.
  int? _pointer;
  Offset _pressedAt = Offset.zero;
  Duration? _lastPress;

  /// Whether the fingers that are down made a double tap, and turn nothing.
  bool _reset = false;

  bool get _enabled => widget.onChanged != null;

  @override
  void didUpdateWidget(CompanionDrag oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_enabled) return;
    _touched = false;
    if (_hand != null) _abandon(oldWidget);
  }

  // Before `dispose`: by then the finger's recognizer has ended too.
  @override
  void deactivate() {
    _touched = false;
    if (_hand != null) _abandon(widget);
    super.deactivate();
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  /// Ends a gesture that nobody will finish. Its owner may not be told while
  /// the tree is being built.
  void _abandon(CompanionDrag widget) {
    _hand = null;
    if (widget.onEnd case final end?) scheduleMicrotask(end);
  }

  void _start(_Hand hand) {
    if (_hand != null || _reset || !_enabled) return;
    setState(() => _hand = hand);
    _at = _told = widget.value;
    widget.onStart?.call();
  }

  void _turn(_Hand hand, double to) {
    if (_hand != hand) return;
    _at = to;
    var value = to.clamp(0.0, 1.0);
    if (widget.steps case final steps?) {
      value = (value * (steps - 1)).round() / (steps - 1);
    }
    if (hand == _Hand.finger) value = widget.snap?.call(value) ?? value;
    if (value == _told) return;
    _told = value;
    widget.onChanged?.call(value);
  }

  void _end(_Hand hand) {
    if (_hand != hand) return;
    setState(() => _hand = null);
    widget.onEnd?.call();
  }

  /// A whole gesture at once.
  void _set(double value) {
    if (_hand != null || !_enabled) return;
    widget.onStart?.call();
    widget.onChanged?.call(value);
    widget.onEnd?.call();
  }

  void _pressed(PointerDownEvent event) {
    if (_fingers++ > 0) return;
    _pointer = event.pointer;
    _pressedAt = event.position;
    final last = _lastPress;
    final second = last != null && event.timeStamp - last < _doubleTap;
    _lastPress = second ? null : event.timeStamp;
    final reset = widget.resetValue;
    if (!second || reset == null) return;
    _set(reset);
    setState(() => _reset = true);
  }

  /// What moves is no tap, also when a page takes it to scroll.
  void _moved(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    // From where a page would take it, which each device says for itself.
    final slop =
        MediaQuery.maybeGestureSettingsOf(context)?.touchSlop ?? kTouchSlop;
    if ((event.position - _pressedAt).distance > slop) _lastPress = null;
  }

  void _cancelled(PointerCancelEvent event) {
    _lastPress = null;
    _lifted(event);
  }

  void _lifted(PointerEvent event) {
    if (--_fingers == 0) _reset = false;
  }

  void _touch(DragDownDetails details) {
    _from = details.localPosition;
    setState(() => _touched = true);
  }

  void _letGo() {
    if (_touched) setState(() => _touched = false);
    _end(_Hand.finger);
  }

  void _dragStarted(DragStartDetails details) {
    // What moved was no tap.
    _lastPress = null;
    _start(_Hand.finger);
  }

  void _dragged(DragUpdateDetails details) {
    final size = context.size!;
    final way = details.localPosition - _from;
    final (part, beside) = widget.axis == Axis.vertical
        ? (-details.primaryDelta! / (size.height - widget.lead), way.dx.abs())
        : (details.primaryDelta! / (size.width - widget.lead), way.dy.abs());
    final finer = widget.isFinerBeside
        ? 1 + math.max(0, beside - _finerFrom) / _finerBy
        : 1;
    _turn(_Hand.finger, _at + part / finer);
  }

  double get _oneStep => widget.steps == null ? 0 : 1 / (widget.steps! - 1);

  double _stepped(int direction, double step) =>
      (widget.value + direction * math.max(step, _oneStep)).clamp(0.0, 1.0);

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowRight => 1,
      LogicalKeyboardKey.arrowDown || LogicalKeyboardKey.arrowLeft => -1,
      _ => 0,
    };
    if (direction == 0 || !_enabled) return KeyEventResult.ignored;
    if (event is KeyUpEvent) {
      _end(_Hand.key);
      return KeyEventResult.handled;
    }
    _start(_Hand.key);
    // A key does not go past the end, so the way back answers at once.
    _turn(
      _Hand.key,
      (_at + direction * math.max(_keyStep, _oneStep)).clamp(0.0, 1.0),
    );
    return KeyEventResult.handled;
  }

  String _textAt(double value) =>
      widget.textAt?.call(value) ?? '${(value * 100).round()}%';

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    slider: true,
    enabled: _enabled,
    label: widget.label,
    value: widget.text,
    increasedValue: _enabled ? _textAt(_stepped(1, _readerStep)) : null,
    decreasedValue: _enabled ? _textAt(_stepped(-1, _readerStep)) : null,
    onIncrease: _enabled ? () => _set(_stepped(1, _readerStep)) : null,
    onDecrease: _enabled ? () => _set(_stepped(-1, _readerStep)) : null,
    child: FocusRing(
      radius: widget.radius,
      child: Focus(
        focusNode: _node,
        canRequestFocus: _enabled,
        onKeyEvent: _onKey,
        // A key that is held while the focus goes away is never lifted here.
        onFocusChange: (focused) {
          if (!focused) _end(_Hand.key);
        },
        child: Listener(
          onPointerDown: _pressed,
          onPointerMove: _moved,
          onPointerUp: _lifted,
          onPointerCancel: _cancelled,
          child: RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            gestures: {
              if (_enabled && widget.axis == Axis.vertical)
                VerticalDragGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<
                      VerticalDragGestureRecognizer
                    >(VerticalDragGestureRecognizer.new, _listen),
              if (_enabled && widget.axis == Axis.horizontal)
                HorizontalDragGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<
                      HorizontalDragGestureRecognizer
                    >(HorizontalDragGestureRecognizer.new, _listen),
            },
            child: ExcludeSemantics(
              child: Opacity(
                opacity: _enabled ? 1 : .38,
                child: widget.builder(
                  context,
                  held: _hand != null || (_touched && !_reset),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  void _listen(DragGestureRecognizer drag) => drag
    // A page that scrolls the same way asks for more than this, so the
    // control wins the finger that is on it.
    ..gestureSettings = _slop
    // Without this a finger that only rests on it is a gesture as well.
    ..onlyAcceptDragOnThreshold = true
    ..onDown = _touch
    ..onStart = _dragStarted
    ..onUpdate = _dragged
    ..onEnd = ((_) => _letGo())
    ..onCancel = _letGo;
}
