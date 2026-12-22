import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/edit_panel/edit_controls_view.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';

import '../../../helpers/helpers.dart';

void main() {
  late List<int> steps;

  setUp(() => steps = []);

  Future<void> pump(WidgetTester tester) async {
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
}
