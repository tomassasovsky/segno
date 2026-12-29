import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/on_screen_keyboard/keyboard_panel.dart';
import 'package:segno/common/on_screen_keyboard/on_screen_keyboard.dart';

import '../../helpers/helpers.dart';

void main() {
  group('showKeyboardPanel', () {
    Future<void> open(WidgetTester tester, {double? width}) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpApp(
        Builder(
          builder: (context) => Center(
            child: TextButton(
              key: const Key('open'),
              onPressed: () => unawaited(
                showKeyboardPanel<void>(
                  context,
                  builder: (context) => KeyboardPanel(
                    key: const Key('panel'),
                    title: 'Title',
                    width: width ?? KeyboardPanel.textWidth,
                    onCancel: () => Navigator.of(context).pop(),
                    field: const KeyboardField(text: 'abc', label: 'Field'),
                    keys: OnScreenKeyboard(
                      layout: OnScreenKeyboardLayout.numeric,
                      doneLabel: 'Set',
                      onKey: (_) {},
                      onBackspace: () {},
                      onDone: () {},
                    ),
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('panel')), findsOneWidget);
    }

    testWidgets('a tap above the panel puts it away', (tester) async {
      await open(tester);
      final panel = tester.getRect(find.byKey(const Key('panel')));
      await tester.tapAt(Offset(panel.center.dx, panel.top / 2));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('panel')), findsNothing);
    });

    testWidgets('a tap beside the narrow panel puts it away', (tester) async {
      await open(tester, width: KeyboardPanel.padWidth);
      final panel = tester.getRect(find.byKey(const Key('panel')));
      await tester.tapAt(Offset(panel.left / 2, panel.center.dy));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('panel')), findsNothing);
    });

    testWidgets('a tap on the panel itself keeps it', (tester) async {
      await open(tester);
      await tester.tap(find.text('Title'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('panel')), findsOneWidget);
    });
  });
}
