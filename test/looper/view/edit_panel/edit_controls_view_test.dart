import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/edit_panel/edit_controls_view.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';

import '../../../helpers/helpers.dart';

void main() {
  late List<int> steps;
  late int resets;

  setUp(() {
    steps = [];
    resets = 0;
  });

  Future<void> pump(WidgetTester tester, {bool canReset = false}) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpApp(
      Scaffold(
        body: SizedBox(
          height: 500,
          child: EditControlsView(
            name: 'BOOM',
            hint: '',
            controls: [
              // A setting with no range: a tap or a turn steps it.
              EditControl(
                tile: const EditTileData(
                  name: 'Output',
                  value: '1-2',
                  fraction: 0,
                ),
                onStep: steps.add,
                onReset: canReset ? () => resets++ : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  final tile = find.byKey(const ValueKey(('edit_tile', 0)));

  testWidgets('a tap on the focused tile with no range steps it', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(steps, [1]);
  });

  testWidgets('starting a drag on it does not step it; only the drag does', (
    tester,
  ) async {
    await pump(tester);
    final gesture = await tester.startGesture(tester.getCenter(tile));
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    expect(steps, isEmpty);
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('a double tap resets a setting that has a default, and its taps '
      'step nothing', (tester) async {
    await pump(tester, canReset: true);
    await tester.tap(tile);
    await tester.pump(const Duration(milliseconds: 50));
    expect(resets, 0);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(resets, 1);
    expect(steps, isEmpty);
  });

  testWidgets('two slow taps reset nothing', (tester) async {
    await pump(tester, canReset: true);
    for (final at in [Duration.zero, const Duration(seconds: 1)]) {
      final finger = await tester.createGesture();
      await finger.down(tester.getCenter(tile), timeStamp: at);
      await finger.up(timeStamp: at);
      await tester.pumpAndSettle();
    }
    expect(resets, 0);
  });
}
