import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/settings/view/setup_kit.dart';

void main() {
  group('SetupFocusable pressed feedback', () {
    Future<void> pump(WidgetTester tester, {VoidCallback? onTap}) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SetupButton(
                  key: const Key('button'),
                  label: 'Eject',
                  onTap: onTap,
                ),
              ),
            ),
          ),
        );

    double opacity(WidgetTester tester) => tester
        .widget<FadeTransition>(
          find.descendant(
            of: find.byKey(const Key('button')),
            matching: find.byType(FadeTransition),
          ),
        )
        .opacity
        .value;

    testWidgets('dims to 40 % at touch-down and eases back over 150 ms', (
      tester,
    ) async {
      var taps = 0;
      await pump(tester, onTap: () => taps++);
      expect(opacity(tester), 1);

      final finger = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('button'))),
      );
      await tester.pump();
      expect(opacity(tester), SetupFocusable.pressedOpacity);
      // Held, it stays dimmed.
      await tester.pump(const Duration(milliseconds: 400));
      expect(opacity(tester), SetupFocusable.pressedOpacity);

      await finger.up();
      await tester.pump();
      expect(taps, 1);
      await tester.pump(const Duration(milliseconds: 75));
      final halfway = opacity(tester);
      expect(halfway, greaterThan(SetupFocusable.pressedOpacity));
      expect(halfway, lessThan(1));
      await tester.pump(const Duration(milliseconds: 75));
      expect(opacity(tester), 1);
      // No ink anywhere.
      expect(find.byType(InkWell), findsNothing);
    });

    testWidgets('a finger that slides off eases back without a tap', (
      tester,
    ) async {
      var taps = 0;
      await pump(tester, onTap: () => taps++);
      final finger = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('button'))),
      );
      await tester.pump();
      expect(opacity(tester), SetupFocusable.pressedOpacity);
      await finger.moveBy(const Offset(0, 300));
      await finger.up();
      await tester.pumpAndSettle();
      expect(opacity(tester), 1);
      expect(taps, 0);
    });

    testWidgets('a disabled control does not react', (tester) async {
      await pump(tester);
      final finger = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('button'))),
      );
      await tester.pump();
      expect(opacity(tester), 1);
      await finger.up();
    });
  });
}
