import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/notices/notices.dart';

import '../../helpers/helpers.dart';

void main() {
  Future<void> pump(WidgetTester tester, {required String source}) =>
      tester.pumpApp(
        Center(
          child: SizedBox(
            width: 600,
            child: NoticeSentence(
              source: source,
              title: 'Recording did not start',
              titleStyle: const TextStyle(fontSize: 24),
              body: 'Press Record again',
              sourceStyle: const TextStyle(fontSize: 24),
            ),
          ),
        ),
      );

  testWidgets('a long track name is cut at a third of the line and the '
      'message keeps its room', (tester) async {
    await pump(tester, source: 'An extremely long track name ' * 6);
    expect(tester.takeException(), isNull);
    final source = tester.getRect(
      find.byKey(const Key('notice_sentence_source')),
    );
    expect(source.width, lessThanOrEqualTo(200));
    expect(find.byKey(const Key('notice_sentence_title')), findsOneWidget);
  });

  for (final (width, wraps, said) in [
    (600.0, false, 'RC-20 Acoustic guitar is off'),
    (300.0, false, 'RC-20 is off'),
    // Shorter on one line, before two.
    (300.0, true, 'RC-20 is off'),
    // Neither fits: the title stays alone.
    (200.0, false, null),
  ]) {
    testWidgets('at ${width.toInt()} px${wraps ? ' over two lines' : ''} it '
        'says ${said ?? 'no body'}', (tester) async {
      await tester.pumpApp(
        Center(
          child: SizedBox(
            width: width,
            child: NoticeSentence(
              title: 'Effects',
              titleStyle: const TextStyle(fontSize: 12),
              body: 'RC-20 Acoustic guitar is off',
              shortBody: 'RC-20 is off',
              bodyStyle: const TextStyle(fontSize: 12),
              wraps: wraps,
              maxLines: wraps ? 2 : null,
            ),
          ),
        ),
      );
      final words = tester
          .widgetList<RichText>(find.byType(RichText))
          .map((text) => text.text.toPlainText())
          .join(' ');
      for (final body in ['RC-20 Acoustic guitar is off', 'RC-20 is off']) {
        expect(words.contains(body), body == said, reason: words);
      }
    });
  }

  testWidgets('a short track name is drawn whole', (tester) async {
    await pump(tester, source: 'VOX');
    expect(tester.takeException(), isNull);
    expect(find.text('VOX'), findsOneWidget);
  });

  for (final (width, said) in [
    // Each fits a line: the body has the second to itself.
    (240.0, 'Weak\nUse the charger'),
    // The body is longer than a line: the sentence flows over the two.
    (170.0, 'Weak  Use the charger'),
  ]) {
    testWidgets('over two lines at ${width.toInt()} px it says "$said"', (
      tester,
    ) async {
      await tester.pumpApp(
        Center(
          child: SizedBox(
            width: width,
            child: const NoticeSentence(
              title: 'Weak',
              titleStyle: TextStyle(fontSize: 12),
              body: 'Use the charger',
              bodyStyle: TextStyle(fontSize: 12),
              wraps: true,
              maxLines: 2,
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final text = tester.widget<RichText>(
        find.descendant(
          of: find.byKey(const Key('notice_sentence_wrapped')),
          matching: find.byType(RichText),
        ),
      );
      expect(text.text.toPlainText(), said);
      expect(text.textAlign, TextAlign.center);
    });
  }
}
