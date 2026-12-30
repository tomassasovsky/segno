import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Every text under [within] that does not show in full, described as
/// `"<text>": <why>`: an ellipsis or a cut line, a single line wider than its
/// box, or a box reaching past a clip above it.
///
/// Text inside a scale-down `FittedBox` is drawn smaller, not cut, so it
/// passes; the box it is measured in is the one before the scale.
List<String> clippedTexts(WidgetTester tester, {Finder? within}) {
  final found = <String>[];
  for (final (:paragraph, :text) in _paragraphs(tester, within)) {
    final why = _whyClipped(paragraph);
    if (why != null) found.add('"$text": $why');
  }
  return found;
}

/// The texts on screen that show in full neither with every scrollable at
/// its start nor at its end: [clippedTexts] for a page that scrolls. The
/// scrollables are left at their start.
Future<List<String>> clippedTextsAtScrollEnds(WidgetTester tester) async {
  Future<void> jump({required bool end}) async {
    for (final scrollable in tester.stateList<ScrollableState>(
      find.byType(Scrollable),
    )) {
      final position = scrollable.position;
      position.jumpTo(
        end ? position.maxScrollExtent : position.minScrollExtent,
      );
    }
    await tester.pump();
  }

  final atStart = clippedTexts(tester).toSet();
  await jump(end: true);
  final atEnd = clippedTexts(tester).toSet();
  await jump(end: false);
  return atStart.intersection(atEnd).toList();
}

/// The laid-out paragraphs with text under [within], or on the whole screen.
Iterable<({RenderParagraph paragraph, String text})> _paragraphs(
  WidgetTester tester,
  Finder? within,
) sync* {
  final finder = within == null
      ? find.byType(RichText)
      : find.descendant(of: within, matching: find.byType(RichText));
  for (final paragraph in tester.renderObjectList<RenderParagraph>(finder)) {
    final text = paragraph.text.toPlainText().trim();
    if (text.isNotEmpty && paragraph.attached) {
      yield (paragraph: paragraph, text: text);
    }
  }
}

String? _whyClipped(RenderParagraph paragraph) {
  if (paragraph.didExceedMaxLines) return 'ellipsized or cut to its lines';
  final singleLine = paragraph.maxLines == 1 || !paragraph.softWrap;
  if (singleLine) {
    final natural = paragraph.getMaxIntrinsicWidth(double.infinity);
    if (natural > paragraph.size.width + 0.5) {
      return 'needs ${natural.toStringAsFixed(1)} px, has '
          '${paragraph.size.width.toStringAsFixed(1)}';
    }
  }
  final box = _globalRect(paragraph);
  var node = paragraph.parent;
  while (node != null) {
    if (node is RenderClipRect ||
        node is RenderClipRRect ||
        node is RenderClipPath ||
        (node is RenderFittedBox && node.clipBehavior != Clip.none)) {
      final clip = _globalRect(node as RenderBox);
      // A little slack for places between two pixels.
      if (box.left < clip.left - 1 ||
          box.right > clip.right + 1 ||
          box.top < clip.top - 1 ||
          box.bottom > clip.bottom + 1) {
        return 'reaches past the clip of ${node.runtimeType}';
      }
    }
    node = node.parent;
  }
  return null;
}

Rect _globalRect(RenderBox box) =>
    MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size);
