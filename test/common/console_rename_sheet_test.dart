import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/console_rename_sheet.dart';

import '../helpers/helpers.dart';

void main() {
  testWidgets('the rename sheet has the number row, and keeps its size over '
      'the symbols (SEG-172)', (tester) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpApp(
      Builder(
        builder: (context) => TextButton(
          onPressed: () => unawaited(
            showConsoleRenameSheet(
              context,
              title: 'Rename track 3',
              current: 'RC',
              fieldLabel: 'Track name',
            ),
          ),
          child: const Text('Open'),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('7'));
    await tester.pump();
    expect(find.text('RC7'), findsOneWidget);

    final sheet = find.byKey(const Key('console_rename_sheet'));
    final letters = tester.getRect(sheet);
    await tester.tap(find.byKey(const Key('keyboard_layer')));
    await tester.pumpAndSettle();
    expect(find.text('~'), findsOneWidget);
    expect(tester.getRect(sheet), letters);
  });

  group('while a name is being saved (SEG-152)', () {
    final sheet = find.byKey(const Key('console_rename_sheet'));
    final cancel = find.byKey(const Key('console_rename_cancel'));

    /// The sheet over a page of its own, its save pending on [save].
    Future<void> openOverPage(
      WidgetTester tester,
      Completer<String?> save,
    ) async {
      await tester.pumpApp(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  body: Builder(
                    builder: (context) => TextButton(
                      onPressed: () => unawaited(
                        showConsoleRenameSheet(
                          context,
                          title: 'Rename',
                          current: 'RC',
                          fieldLabel: 'Name',
                          onSave: (_) => save.future,
                        ),
                      ),
                      child: const Text('rename'),
                    ),
                  ),
                ),
              ),
            ),
            child: const Text('page'),
          ),
        ),
      );
      await tester.tap(find.text('page'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('rename'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
    }

    testWidgets('nothing can be typed, and the keys come back with a refusal', (
      tester,
    ) async {
      final save = Completer<String?>();
      await openOverPage(tester, save);
      await tester.tap(find.text('7'), warnIfMissed: false);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();
      expect(find.text('RC'), findsOneWidget);

      save.complete('No room');
      await tester.pumpAndSettle();
      expect(find.text('No room'), findsOneWidget);
      await tester.tap(find.text('7'));
      await tester.pumpAndSettle();
      expect(find.text('RC7'), findsOneWidget);
    });

    testWidgets('a save that ends as Cancel closes the sheet leaves the page '
        'under it open', (tester) async {
      final save = Completer<String?>();
      await openOverPage(tester, save);
      await tester.tap(cancel);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(sheet, findsOneWidget, reason: 'still on its way out');
      save.complete(null);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(find.text('rename'), findsOneWidget);
    });

    testWidgets('a save that ends under something opened over the sheet '
        'closes the sheet alone', (tester) async {
      final save = Completer<String?>();
      await openOverPage(tester, save);
      showDialog<void>(
        context: tester.element(sheet),
        builder: (_) => const Text('over'),
      );
      await tester.pumpAndSettle();
      save.complete(null);
      await tester.pumpAndSettle();
      expect(find.text('over'), findsOneWidget);
      expect(sheet, findsNothing);
    });
  });
}
