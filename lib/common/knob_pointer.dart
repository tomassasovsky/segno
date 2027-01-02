import 'package:flutter/widgets.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/common/focus_ring.dart';
import 'package:segno/common/sheet_scroll_fade.dart';

/// The console's knob as a pointer: which control it is on is the focus, and
/// whether that shows is the focus manager's highlight mode, which every
/// [FocusRing] follows.
///
/// The mark shows from the first turn or press until a finger touches the
/// screen. With the mark hidden, that first turn or press only shows it, so
/// the knob never acts on a control the player cannot see is chosen.
abstract final class KnobPointer {
  /// Shows the mark.
  static void show() => FocusManager.instance.highlightStrategy =
      FocusHighlightStrategy.alwaysTraditional;

  /// A touch takes the screen from the knob: Flutter's own rule hides the
  /// mark for a finger and keeps it for a keyboard.
  static void touched() => FocusManager.instance.highlightStrategy =
      FocusHighlightStrategy.automatic;

  /// Shows the mark, and is true when that is all this turn or press does:
  /// the mark was hidden and there is a control to show it on.
  ///
  /// A control that already takes the turns (a slider being set) is one the
  /// player chose, so the knob goes on with it at once.
  static bool reveals() {
    final manager = FocusManager.instance;
    final hidden = manager.highlightMode == FocusHighlightMode.touch;
    show();
    final focused = manager.primaryFocus;
    final context = focused?.context;
    if (!hidden ||
        context == null ||
        focused is FocusScopeNode ||
        focused!.skipTraversal) {
      return false;
    }
    const turn = EncoderTurnIntent(1);
    final held = Actions.maybeFind<EncoderTurnIntent>(context, intent: turn);
    if (held != null && held.isEnabled(turn)) return false;
    _bringIntoView(context);
    return true;
  }

  /// Moves the focus by [delta] controls. The first one only shows the mark
  /// when that was hidden.
  static void move(int delta) {
    final steps = reveals() ? delta.abs() - 1 : delta.abs();
    for (var step = 0; step < steps; step++) {
      final node = FocusManager.instance.primaryFocus;
      if (node == null) return;
      delta > 0 ? node.nextFocus() : node.previousFocus();
      final next = node.nearestScope?.focusedChild?.context;
      if (next != null) _bringIntoView(next);
    }
  }

  /// Moving focus scrolls only the way the turn goes, and only to the
  /// control's own edge. This scrolls either way, and leaves room for the
  /// ring clear of a list's faded edge.
  static void _bringIntoView(BuildContext control) {
    if (control.findRenderObject() case final RenderBox box when box.hasSize) {
      box.showOnScreen(
        rect: (Offset.zero & box.size).inflate(SheetScrollFade.height),
      );
    }
  }
}
