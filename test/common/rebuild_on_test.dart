import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/rebuild_on.dart';

void main() {
  group(RebuildOn, () {
    late int built;

    setUp(() => built = 0);

    Future<void> pump(
      WidgetTester tester,
      List<Object?> values, {
      String text = 'a',
      TextDirection direction = TextDirection.ltr,
    }) => tester.pumpWidget(
      Directionality(
        textDirection: direction,
        child: RebuildOn(
          values: values,
          builder: (context) {
            built++;
            return Text('$text ${Directionality.of(context).name}');
          },
        ),
      ),
    );

    testWidgets('leaves its part alone while the values are equal', (
      tester,
    ) async {
      await pump(tester, [1, null]);
      await pump(tester, [1, null], text: 'b');
      expect(built, 1);
      expect(find.text('a ltr'), findsOneWidget);
    });

    testWidgets('builds it again when a value changes', (tester) async {
      await pump(tester, [1, null]);
      await pump(tester, [1, 2], text: 'b');
      expect(built, 2);
      expect(find.text('b ltr'), findsOneWidget);
    });

    testWidgets('builds it again when what it depends on changes', (
      tester,
    ) async {
      await pump(tester, [1]);
      await pump(tester, [1], direction: TextDirection.rtl);
      expect(find.text('a rtl'), findsOneWidget);
    });
  });
}
