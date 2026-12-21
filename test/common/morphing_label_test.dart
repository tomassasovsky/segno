import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/morphing_label.dart';

void main() {
  Widget label(String text, {bool still = false}) => MediaQuery(
    data: MediaQueryData(disableAnimations: still),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.centerRight,
        child: MorphingLabel(
          text: text,
          style: const TextStyle(fontSize: 20),
        ),
      ),
    ),
  );

  double opacityOf(WidgetTester tester, String text) {
    final found = find.ancestor(
      of: find.text(text),
      matching: find.byType(Opacity),
    );
    if (found.evaluate().isEmpty) return 0;
    return tester.widget<Opacity>(found.first).opacity;
  }

  testWidgets('hands over one label at a time while the width eases', (
    tester,
  ) async {
    await tester.pumpWidget(label('Mute'));
    final from = tester.getSize(find.byType(MorphingLabel)).width;
    await tester.pumpWidget(label('Unmute'));

    final widths = <double>[];
    for (var frame = 0; frame < 12; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      final old = opacityOf(tester, 'Mute');
      final fresh = opacityOf(tester, 'Unmute');
      expect(old == 0 || fresh == 0, isTrue, reason: 'frame $frame');
      widths.add(tester.getSize(find.byType(MorphingLabel)).width);
    }
    await tester.pumpAndSettle();
    final to = tester.getSize(find.byType(MorphingLabel)).width;
    expect(to, greaterThan(from));
    // Eased, not jumped: some frames sit between the two widths.
    expect(widths.where((w) => w > from && w < to), isNotEmpty);
    expect(opacityOf(tester, 'Unmute'), 1);
    expect(find.text('Mute'), findsNothing);
    // Anchored at the right: the right edge never moves.
    expect(tester.getTopRight(find.byType(MorphingLabel)).dx, 800);
  });

  testWidgets('with reduced motion the width jumps and the labels still '
      'hand over', (tester) async {
    await tester.pumpWidget(label('Mute', still: true));
    await tester.pumpWidget(label('Unmute', still: true));
    await tester.pump(const Duration(milliseconds: 40));
    expect(find.byType(AnimatedSize), findsNothing);
    expect(opacityOf(tester, 'Unmute'), 0);
    await tester.pumpAndSettle();
    expect(opacityOf(tester, 'Unmute'), 1);
  });
}
