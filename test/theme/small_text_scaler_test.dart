import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/theme.dart';

void main() {
  group('SmallTextScaler', () {
    const scaler = SmallTextScaler();

    test('grows small text by a fifth', () {
      expect(scaler.scale(10), closeTo(12, 1e-9));
      expect(scaler.scale(16), closeTo(19.2, 1e-9));
      expect(scaler.scale(18), closeTo(21.6, 1e-9));
      expect(scaler.scale(20), closeTo(24, 1e-9));
    });

    test('grows small text no further than the row size', () {
      expect(scaler.scale(21), SmallTextScaler.limit);
      expect(scaler.scale(22), SmallTextScaler.limit);
      expect(scaler.scale(23.9), SmallTextScaler.limit);
    });

    test('keeps text at the row size and above at its own size', () {
      for (final size in const [24.0, 26.0, 30.0, 44.0, 120.0]) {
        expect(scaler.scale(size), size);
      }
    });

    test('never draws a larger size smaller than a smaller one', () {
      var previous = 0.0;
      for (var size = 1.0; size <= 60; size += 0.5) {
        final scaled = scaler.scale(size);
        expect(scaled, greaterThanOrEqualTo(previous));
        expect(scaled, greaterThanOrEqualTo(size));
        previous = scaled;
      }
    });

    test('applies the platform scaling after the rule', () {
      const scaled = SmallTextScaler(base: TextScaler.linear(2));
      expect(scaled.scale(20), closeTo(48, 1e-9));
      expect(scaled.scale(44), 88);
    });

    test('compares by its base', () {
      expect(const SmallTextScaler(), const SmallTextScaler());
      expect(
        const SmallTextScaler(),
        isNot(const SmallTextScaler(base: TextScaler.linear(2))),
      );
    });

    // MediaQueryData compares scalers by their factor: a scaler that reported
    // its base's would rebuild no text when Large is turned on.
    testWidgets('a change of Text size redraws the text', (tester) async {
      Future<void> pumpWith(TextScaler scaler) => tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: MediaQueryData(textScaler: scaler),
            child: const AppText(
              'Starts on the bar',
              style: TextStyle(fontSize: 20),
            ),
          ),
        ),
      );
      double drawn() {
        final paragraph = tester.renderObject<RenderParagraph>(
          find.byType(RichText),
        );
        return paragraph.textScaler.scale(20);
      }

      await pumpWith(TextScaler.noScaling);
      expect(drawn(), 20);
      await pumpWith(const SmallTextScaler());
      expect(drawn(), closeTo(24, 1e-9));
      await pumpWith(TextScaler.noScaling);
      expect(drawn(), 20);
    });
  });
}
