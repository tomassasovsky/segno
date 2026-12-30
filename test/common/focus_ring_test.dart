import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/focus_ring.dart';
import 'package:segno/common/knob_pointer.dart';
import 'package:segno/theme/theme.dart';

import '../helpers/helpers.dart';

void main() {
  group(FocusRing, () {
    late FocusNode node;
    setUp(() {
      node = FocusNode();
      addTearDown(node.dispose);
    });

    PaintPattern ring(WidgetTester tester) => paints
      ..rrect(
        color: tester.element(find.byType(FocusRing)).surface.encoderFocus,
        strokeWidth: FocusRing.width,
        style: PaintingStyle.stroke,
      );

    Future<void> pump(WidgetTester tester, {ThemeData? theme}) =>
        tester.pumpApp(
          Center(
            child: Focus(
              focusNode: node,
              child: const FocusRing(child: SizedBox.square(dimension: 60)),
            ),
          ),
          theme: theme,
        );

    Finder drawing() => find.descendant(
      of: find.byType(FocusRing),
      matching: find.byType(CustomPaint),
    );

    testWidgets('is drawn on the focused control only, until a touch', (
      tester,
    ) async {
      await pump(tester);
      KnobPointer.show();
      await tester.pump();
      expect(drawing(), isNot(ring(tester)));

      node.requestFocus();
      await tester.pumpAndSettle();
      expect(drawing(), ring(tester));

      await tester.tapAt(const Offset(5, 5));
      KnobPointer.touched();
      await tester.pump();
      expect(node.hasPrimaryFocus, isTrue);
      expect(drawing(), isNot(ring(tester)));

      KnobPointer.show();
      await tester.pump();
      expect(drawing(), ring(tester));
    });

    testWidgets('is a lighter blue in high contrast', (tester) async {
      await pump(tester, theme: AppTheme.highContrast);
      node.requestFocus();
      KnobPointer.show();
      await tester.pump();
      expect(
        tester.element(find.byType(FocusRing)).surface.encoderFocus,
        const Color(0xFF7DD8FF),
      );
      expect(drawing(), ring(tester));
    });

    testWidgets('follows a node of its own, for a control that keeps its '
        'focus inside', (tester) async {
      await tester.pumpApp(
        FocusRing(
          focusNode: node,
          child: TextButton(
            focusNode: node,
            onPressed: () {},
            child: const Text('inside'),
          ),
        ),
      );
      node.requestFocus();
      await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(drawing().first, ring(tester));
    });
  });
}
