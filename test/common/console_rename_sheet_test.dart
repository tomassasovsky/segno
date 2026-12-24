import 'dart:async';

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
}
