import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Where the parts of a settings row stand: the left edges of its dot and of
/// its first line of text, and the box of its chevron.
typedef RowEdges = ({double? dot, double text, Rect chevron});

/// The [RowEdges] of the row that [text] names. [chevrons] finds every
/// chevron on the page.
RowEdges rowEdges(
  WidgetTester tester, {
  required Finder text,
  required Finder chevrons,
}) {
  final words = tester.getRect(text);
  bool beside(Rect rect) =>
      rect.center.dy > words.top - 24 && rect.center.dy < words.bottom + 24;
  final dots =
      [
        for (final element in find.byWidgetPredicate(_isDot).evaluate())
          tester.getRect(find.byElementPredicate((e) => e == element)),
      ].where(
        (r) => beside(r) && r.right <= words.left && words.left - r.right < 40,
      );
  final arrows =
      [
          for (final element in chevrons.evaluate())
            tester.getRect(find.byElementPredicate((e) => e == element)),
        ].where((r) => beside(r) && r.left > words.right).toList()
        ..sort((a, b) => a.left.compareTo(b.left));
  return (
    dot: dots.isEmpty ? null : dots.first.left,
    text: words.left,
    chevron: arrows.first,
  );
}

bool _isDot(Widget widget) =>
    widget is Container &&
    widget.constraints == BoxConstraints.tight(const Size.square(14));
