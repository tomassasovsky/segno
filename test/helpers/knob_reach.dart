import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart';
import 'package:segno/common/focus_ring.dart';

/// Fails unless the console's knob reaches everything a finger can tap on the
/// screen now, and each control it lands on carries the mark that shows it.
///
/// [except] are the keys of taps the knob does not need, such as the space
/// around a sheet, which only closes it.
void expectKnobReachesEveryTap(
  WidgetTester tester, {
  Set<Key> except = const {},
}) {
  final taps = find
      .byWidgetPredicate(
        (widget) =>
            !except.contains(widget.key) &&
            (widget is GestureDetector &&
                    (widget.onTap != null || widget.onTapUp != null) ||
                widget is InkResponse && widget.onTap != null),
      )
      .hitTestable();
  expect(taps, findsWidgets);
  for (final tap in taps.evaluate()) {
    final stop = _stopAt(tap);
    final reason = tap.toStringDeep();
    expect(stop, isNotNull, reason: 'the knob cannot reach $reason');
    expect(_isMarked(stop!), isTrue, reason: 'nothing marks $reason');
  }
}

bool _isStop(FocusNode node) =>
    node is! FocusScopeNode && node.canRequestFocus && !node.skipTraversal;

/// The stop of the knob that stands for [tap]: the control around it, or the
/// one inside it.
FocusNode? _stopAt(Element tap) {
  var node = Focus.maybeOf(tap, createDependency: false);
  while (node != null && node is! FocusScopeNode) {
    if (_isStop(node)) return node;
    node = node.parent;
  }
  FocusNode? inside;
  void visit(Element element) {
    if (inside != null) return;
    final node = Focus.maybeOf(element, createDependency: false);
    if (node != null && _isStop(node)) {
      inside = node;
    } else {
      element.visitChildren(visit);
    }
  }

  tap.visitChildren(visit);
  return inside;
}

/// Whether [stop] draws the ring while it has the focus.
bool _isMarked(FocusNode stop) {
  final context = stop.context! as Element;
  if (context.findAncestorWidgetOfExactType<FocusableTapTarget>() != null) {
    return true;
  }
  var marked = false;
  void visit(Element element) {
    if (marked) return;
    marked =
        element.widget is FocusRing &&
        Focus.maybeOf(element, createDependency: false) == stop;
    element.visitChildren(visit);
  }

  visit(context);
  return marked;
}
