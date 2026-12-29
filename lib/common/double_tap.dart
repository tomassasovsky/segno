import 'package:flutter/gestures.dart';

/// Tells a double tap on a control that also turns under a finger.
///
/// It reads the raw presses, so the control's own tap and drag answer at
/// once: `GestureDetector.onDoubleTap` holds the first tap back to wait for
/// a second.
class DoubleTap {
  /// The longest time from one press to the next.
  static const Duration within = Duration(milliseconds: 320);

  Duration? _last;
  Offset _at = Offset.zero;

  /// Whether [event] is the second press of a double tap.
  bool pressed(PointerDownEvent event) {
    final last = _last;
    final second = last != null && event.timeStamp - last < within;
    _last = second ? null : event.timeStamp;
    _at = event.position;
    return second;
  }

  /// The finger went from where it pressed, so that press was no tap: it
  /// turned the control or scrolled the row.
  void moved(PointerMoveEvent event) {
    if ((event.position - _at).distance > kTouchSlop) _last = null;
  }
}
