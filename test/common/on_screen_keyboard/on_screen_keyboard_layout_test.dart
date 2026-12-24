import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/on_screen_keyboard/on_screen_keyboard.dart';

import '../../helpers/helpers.dart';

void main() {
  group('$OnScreenKeyboard layout (#1672)', () {
    for (final layout in OnScreenKeyboardLayout.values) {
      testWidgets('${layout.name}: the outer keys sit on its edges, '
          '${OnScreenKeyboard.keyGap} apart', (tester) async {
        await tester.pumpApp(
          Center(
            child: SizedBox(
              width: 600,
              child: OnScreenKeyboard(
                layout: layout,
                onKey: (_) {},
                onBackspace: () {},
                onDone: () {},
                doneLabel: 'Set',
              ),
            ),
          ),
        );
        final board = tester.getRect(find.byType(OnScreenKeyboard));
        final done = tester.getRect(
          find
              .ancestor(
                of: find.text('Set'),
                matching: find.byType(GestureDetector),
              )
              .first,
        );
        expect(done.right, board.right);
        expect(done.bottom, board.bottom);
        final one = tester.getRect(
          find
              .ancestor(
                of: find.text(
                  layout == OnScreenKeyboardLayout.numeric ? '1' : 'q',
                ),
                matching: find.byType(GestureDetector),
              )
              .first,
        );
        expect(one.left, board.left);
        expect(one.top, board.top);
        final first = layout == OnScreenKeyboardLayout.numeric ? '1' : 'q';
        final next = layout == OnScreenKeyboardLayout.numeric ? '2' : 'w';
        final below = layout == OnScreenKeyboardLayout.numeric ? '4' : 'a';
        Rect keyOf(String text) => tester.getRect(
          find
              .ancestor(
                of: find.text(text),
                matching: find.byType(GestureDetector),
              )
              .first,
        );
        expect(keyOf(next).left - keyOf(first).right, OnScreenKeyboard.keyGap);
        expect(keyOf(below).top - keyOf(first).bottom, OnScreenKeyboard.keyGap);
      });
    }

    for (final showNumberRow in [true, false]) {
      testWidgets('types every printable ASCII character '
          '${showNumberRow ? 'with' : 'without'} the number row (SEG-172)', (
        tester,
      ) async {
        tester.view
          ..physicalSize = const Size(1920, 1080)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final typed = <String>{};
        await tester.pumpApp(
          Center(
            child: SizedBox(
              width: 1392,
              child: OnScreenKeyboard(
                layout: OnScreenKeyboardLayout.text,
                showNumberRow: showNumberRow,
                onKey: typed.add,
                onBackspace: () {},
                onDone: () {},
                doneLabel: 'Set',
              ),
            ),
          ),
        );

        Future<void> tapShown(Iterable<String> characters) async {
          for (final character in characters) {
            final key = find.text(character);
            if (key.evaluate().isEmpty) continue;
            await tester.tap(key.first);
            await tester.pump();
          }
        }

        final letters = [
          for (var c = 0x61; c <= 0x7A; c++) String.fromCharCode(c),
        ];
        await tapShown(letters);
        await tester.tap(find.byKey(const Key('keyboard_shift')));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.byKey(const Key('keyboard_shift')));
        await tester.pump();
        await tapShown(letters.map((letter) => letter.toUpperCase()));
        await tester.tap(find.byKey(const Key('keyboard_space')));
        await tester.tap(find.byKey(const Key('keyboard_layer')));
        await tester.pump();
        final printable = [
          for (var c = 0x20; c <= 0x7E; c++) String.fromCharCode(c),
        ];
        await tapShown(printable);

        expect(printable.where((c) => !typed.contains(c)), isEmpty);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
