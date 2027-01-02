import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  group('clippedTexts', () {
    testWidgets('names the text that has no room, and no other', (
      tester,
    ) async {
      await tester.pumpApp(
        const Column(
          children: [
            Text('Bass'),
            SizedBox(
              width: 40,
              child: Text(
                'Paper Lanterns',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      );

      expect(clippedTexts(tester), [startsWith('"Paper Lanterns"')]);
    });

    testWidgets('names a text that a clip above it cuts', (tester) async {
      await tester.pumpApp(
        const Align(
          alignment: Alignment.topLeft,
          child: ClipRect(
            child: SizedBox(
              height: 8,
              child: OverflowBox(
                alignment: Alignment.topLeft,
                maxHeight: 100,
                child: Text('Bass'),
              ),
            ),
          ),
        ),
      );

      expect(clippedTexts(tester), [startsWith('"Bass"')]);
    });

    testWidgets('names what no scroll position shows whole', (tester) async {
      await tester.pumpApp(
        ListView(
          children: const [
            Text('Verse'),
            SizedBox(height: 2000),
            Text('Chorus'),
          ],
        ),
      );

      expect(await clippedTextsAtScrollEnds(tester), isEmpty);
    });
  });
}
