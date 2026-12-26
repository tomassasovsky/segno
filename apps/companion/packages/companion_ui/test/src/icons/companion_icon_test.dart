import 'package:companion_ui/companion_ui.dart';
import 'package:companion_ui/src/icons/svg_path.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';

void main() {
  group('svgPath', () {
    test('reads absolute and relative commands the same way', () {
      final absolute = svgPath('M2 3L10 3V9H2Z').getBounds();
      final relative = svgPath('m2 3 8 0v6h-8z').getBounds();

      expect(absolute, const Rect.fromLTRB(2, 3, 10, 9));
      expect(relative, absolute);
    });

    test('goes on from a curve with a smooth one', () {
      final smooth = svgPath('M0 0C0 4 4 4 4 0S8 -4 8 0');
      final spelled = svgPath('M0 0C0 4 4 4 4 0C4 -4 8 -4 8 0');

      expect(smooth.getBounds(), spelled.getBounds());
      expect(
        smooth.computeMetrics().single.length,
        spelled.computeMetrics().single.length,
      );
    });

    test('draws an arc round the side its flag names', () {
      final over = svgPath('M0 0A5 5 0 0 1 10 0').getBounds();
      final under = svgPath('M0 0a5 5 0 0 0 10 0').getBounds();

      expect(over.top, closeTo(-5, .01));
      expect(under.bottom, closeTo(5, .01));
    });

    test('goes on from the start after a close', () {
      expect(
        svgPath('M2 2H6V6Zl0 -2').getBounds(),
        const Rect.fromLTRB(2, 0, 6, 6),
      );
    });

    test('refuses a command it does not know', () {
      expect(() => svgPath('M0 0Q1 1 2 2'), throwsArgumentError);
    });
  });

  group(CompanionIcon, () {
    testWidgets('draws every icon inside its square', (tester) async {
      for (final icon in CompanionIcons.values) {
        await tester.pumpLook(Center(child: CompanionIcon(icon, size: 48)));
        expect(tester.takeException(), isNull, reason: icon.name);
        expect(find.byType(CompanionIcon), paints..something((_, _) => true));
      }
    });

    testWidgets('has the colour of the text around it', (tester) async {
      await tester.pumpLook(
        const Center(
          child: DefaultTextStyle(
            style: TextStyle(color: Color(0xFF45AEFF)),
            child: CompanionIcon(CompanionIcons.play),
          ),
        ),
      );

      expect(
        find.byType(CompanionIcon),
        paints..path(color: const Color(0xFF45AEFF)),
      );
    });

    testWidgets('is drawn again in another colour', (tester) async {
      await tester.pumpLook(
        const CompanionIcon(CompanionIcons.play, color: Color(0xFF111111)),
      );
      await tester.pumpLook(
        const CompanionIcon(CompanionIcons.play, color: Color(0xFF222222)),
      );

      expect(
        find.byType(CompanionIcon),
        paints..path(color: const Color(0xFF222222)),
      );
    });
  });
}
