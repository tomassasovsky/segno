import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/app_theme.dart';

void main() {
  group('SetupFocusable pressed feedback', () {
    Future<void> pump(WidgetTester tester, {VoidCallback? onTap}) =>
        tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.neon,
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

  group('SetupSlider', () {
    late List<String> calls;

    setUp(() => calls = []);

    Widget slider({Key? key}) => MaterialApp(
      theme: AppTheme.neon,
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 600,
            child: SetupSlider(
              key: key,
              value: 0.5,
              label: 'half',
              onChanged: (v) => calls.add('changed'),
              onChangeEnd: (v) => calls.add('end'),
              onChangeCancel: () => calls.add('cancel'),
            ),
          ),
        ),
      ),
    );

    testWidgets('a drag that ends says end, not cancel', (tester) async {
      await tester.pumpWidget(slider());
      await tester.drag(find.byType(SetupSliderTrack), const Offset(100, 0));
      await tester.pump();
      expect(calls.last, 'end');
      expect(calls, isNot(contains('cancel')));
    });

    testWidgets('a slider taken away mid-drag says cancel', (tester) async {
      await tester.pumpWidget(slider());
      final finger = await tester.startGesture(
        tester.getCenter(find.byType(SetupSliderTrack)),
      );
      await finger.moveBy(const Offset(60, 0));
      await tester.pump();
      expect(calls, contains('changed'));
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      expect(calls.last, 'cancel');
      expect(calls, isNot(contains('end')));
      await finger.up();
    });

    testWidgets('a slider taken away with no drag says nothing', (
      tester,
    ) async {
      await tester.pumpWidget(slider());
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      expect(calls, isEmpty);
    });

    testWidgets('with onDragBy a tap does nothing and a drag tells its '
        'distance, whatever the label does', (tester) async {
      final shares = <double>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.neon,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 600,
                child: StatefulBuilder(
                  builder: (context, setState) => SetupSlider(
                    value: 0.5,
                    label: shares.isEmpty ? '1' : 'a much longer label',
                    onChanged: null,
                    onDragBy: (share) => setState(() => shares.add(share)),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final box = tester.getRect(find.byType(SetupSliderTrack));
      final near = Offset(box.left + 20, box.center.dy);
      await tester.tapAt(near);
      await tester.pump(const Duration(milliseconds: 400));
      expect(shares, isEmpty);

      final finger = await tester.startGesture(near);
      await finger.moveBy(Offset(box.width / 10, 0));
      await tester.pump();
      await finger.moveBy(Offset(box.width / 10, 0));
      await tester.pump();
      expect(shares.last, closeTo(0.2, 1e-9));
      await finger.up();
    });
  });
}
