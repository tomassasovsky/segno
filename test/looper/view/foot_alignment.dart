import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/foot_stage.dart';

/// Where [text]'s glyphs are on screen, not the box they are laid out in.
Rect inkOf(WidgetTester tester, Finder text) {
  final paragraph = _paragraph(tester, text);
  final box = paragraph
      .getBoxesForSelection(
        TextSelection(
          baseOffset: 0,
          extentOffset: paragraph.text.toPlainText().length,
        ),
      )
      .map((box) => box.toRect())
      .reduce((a, b) => a.expandToInclude(b));
  return MatrixUtils.transformRect(paragraph.getTransformTo(null), box);
}

/// Expects every one of [texts] to stand on the same line.
void expectLevel(WidgetTester tester, List<Finder> texts) {
  final lines = [for (final text in texts) _baseline(tester, text)];
  for (final line in lines) {
    expect(
      line,
      moreOrLessEquals(lines.first, epsilon: 0.01),
      reason: '$lines',
    );
  }
}

/// Expects the parts of [column] to share one left and one right edge: the
/// loop's head and bar, the meter, the line with [value] over the one with
/// [note], and the track pedal's card when it has one.
void expectColumnEdges(
  WidgetTester tester, {
  required Finder column,
  required String value,
  required String note,
  bool card = false,
}) {
  Finder part(Finder matching) =>
      find.descendant(of: column, matching: matching);
  final head = tester.getRect(part(find.byType(FootLoopHeader)));
  for (final type in [
    FootLoopBar,
    FootMeter,
    FootSoft,
    if (card) FootTrackCard,
  ]) {
    final rect = tester.getRect(part(find.byType(type)));
    expect((rect.left, rect.right), (head.left, head.right), reason: '$type');
  }
  expect(tester.getRect(part(find.byType(FootFigure))).left, head.left);
  expect(part(find.text(value)), findsWidgets);
  expect(part(find.text(note)), findsOneWidget);
}

RenderParagraph _paragraph(WidgetTester tester, Finder text) =>
    tester.renderObject<RenderParagraph>(
      find.descendant(of: text, matching: find.byType(RichText)),
    );

double _baseline(WidgetTester tester, Finder text) {
  final paragraph = _paragraph(tester, text);
  final line = paragraph.getDryBaseline(
    paragraph.constraints,
    TextBaseline.alphabetic,
  )!;
  return MatrixUtils.transformPoint(
    paragraph.getTransformTo(null),
    Offset(0, line),
  ).dy;
}
