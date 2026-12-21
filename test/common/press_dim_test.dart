import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/press_dim.dart';

void main() {
  testWidgets('dims at once on touch-down and eases back on release', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      Center(
        child: PressDim(
          child: GestureDetector(
            onTap: () => taps++,
            behavior: HitTestBehavior.opaque,
            child: const SizedBox.square(dimension: 100),
          ),
        ),
      ),
    );
    double opacity() => tester
        .widget<FadeTransition>(find.byType(FadeTransition))
        .opacity
        .value;

    expect(opacity(), 1);
    final finger = await tester.startGesture(
      tester.getCenter(find.byType(PressDim)),
    );
    await tester.pump();
    expect(opacity(), PressDim.pressedOpacity);

    await finger.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 75));
    expect(opacity(), allOf(greaterThan(0.4), lessThan(1)));
    await tester.pump(const Duration(milliseconds: 100));
    expect(opacity(), 1);
    expect(taps, 1);
  });
}
