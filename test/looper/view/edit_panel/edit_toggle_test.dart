import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/theme/theme.dart';

import '../../../helpers/helpers.dart';

void main() {
  Future<void> pump(WidgetTester tester, {required bool on}) =>
      tester.pumpApp(Center(child: EditToggle(on: on)));

  BoxDecoration track(WidgetTester tester) =>
      tester
              .widget<AnimatedContainer>(find.byType(AnimatedContainer).first)
              .decoration!
          as BoxDecoration;

  BoxDecoration knob(WidgetTester tester) =>
      tester
              .widget<AnimatedContainer>(find.byType(AnimatedContainer).last)
              .decoration!
          as BoxDecoration;

  testWidgets("on is Setup's switch: a white 96 x 52 track with its dark "
      'knob at the right', (tester) async {
    await pump(tester, on: true);
    final surface = tester.element(find.byType(EditToggle)).surface;
    expect(tester.getSize(find.byType(EditToggle)), const Size(96, 52));
    expect(track(tester).color, surface.textPrimary);
    expect(track(tester).borderRadius, BorderRadius.circular(26));
    expect(knob(tester).color, surface.background);
    expect(
      tester.widget<AnimatedAlign>(find.byType(AnimatedAlign)).alignment,
      Alignment.centerRight,
    );
  });

  testWidgets('off is a dark track with a grey knob at the left, and the '
      'change moves over 160 ms', (tester) async {
    await pump(tester, on: false);
    final surface = tester.element(find.byType(EditToggle)).surface;
    expect(track(tester).color, surface.control);
    expect(knob(tester).color, surface.textTertiary);
    expect(
      tester.widget<AnimatedAlign>(find.byType(AnimatedAlign)).alignment,
      Alignment.centerLeft,
    );
    expect(
      tester.widget<AnimatedAlign>(find.byType(AnimatedAlign)).duration,
      const Duration(milliseconds: 160),
    );
  });
}
