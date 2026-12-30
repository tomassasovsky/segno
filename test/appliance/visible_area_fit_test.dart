import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/appliance/visible_area.dart';
import 'package:segno/appliance/visible_area_fit.dart';
import 'package:segno/theme/theme.dart';

void main() {
  const area = (left: 14, top: 10, right: 18, bottom: 12);
  const panel = (width: 1920, height: 1080);

  group('fitVisibleArea', () {
    test('keeps the proportions, inside the area and centred in it', () {
      final fit = fitVisibleArea(area, width: 1920, height: 1080);
      expect(fit.scale, closeTo(1058 / 1080, 1e-9));
      expect(fit.top, closeTo(10, 1e-9));
      final width = 1920 * fit.scale;
      expect(fit.left - 14, closeTo(1920 - 18 - (fit.left + width), 1e-9));
      expect(fit.left, greaterThanOrEqualTo(14));
    });

    test('takes panel pixels through the pixel ratio', () {
      final physical = fitVisibleArea(area, width: 1024, height: 600);
      final logical = fitVisibleArea(
        area,
        width: 640,
        height: 375,
        pixelRatio: 1.6,
      );
      expect(logical.scale, closeTo(physical.scale, 1e-9));
      expect(logical.left * 1.6, closeTo(physical.left, 1e-9));
      expect(logical.top * 1.6, closeTo(physical.top, 1e-9));
    });
  });

  group(VisibleAreaFit, () {
    late List<Offset> taps;

    Future<void> pump(WidgetTester tester, VisibleArea area) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => VisibleAreaFit(area: area, child: child),
          home: Listener(
            key: const Key('page'),
            behavior: HitTestBehavior.opaque,
            onPointerDown: (event) => taps.add(event.localPosition),
            child: const _Counter(),
          ),
        ),
      );
    }

    setUp(() => taps = []);

    testWidgets('a target is drawn, and touched, where panelPointOf says', (
      tester,
    ) async {
      await pump(tester, area);
      for (final point in const [
        (x: 0.0625, y: 0.111),
        (x: 0.9375, y: 0.889),
        (x: 0.5, y: 0.5),
      ]) {
        final at = panelPointOf(point, area: area, panel: panel);
        final global = Offset(at.x * 1920, at.y * 1080);
        final layout = Offset(point.x * 1920, point.y * 1080);
        final box = tester.renderObject<RenderBox>(
          find.byKey(const Key('page')),
        );
        expect((box.localToGlobal(layout) - global).distance, lessThan(1e-6));
        await tester.tapAt(global);
        expect((taps.last - layout).distance, lessThan(1e-6));
      }
      // The covered margin presses nothing.
      final count = taps.length;
      await tester.tapAt(const Offset(4, 540));
      expect(taps, hasLength(count));
    });

    testWidgets('fills the covered margin with four plain rectangles', (
      tester,
    ) async {
      await pump(tester, area);
      final fit = tester.renderObject<RenderVisibleAreaFit>(
        find.byType(VisibleAreaFit),
      );
      final shown = fitVisibleArea(area, width: 1920, height: 1080);
      final right = shown.left + 1920 * shown.scale;
      const near = 0.01;
      Matcher margin(double l, double t, double r, double b) =>
          rectMoreOrLessEquals(Rect.fromLTRB(l, t, r, b), epsilon: near);
      expect(
        fit,
        paints
          ..something(
            (method, arguments) =>
                method == #drawRect &&
                margin(0, 0, 1920, 10).matches(arguments[0], {}),
          )
          ..something(
            (method, arguments) =>
                method == #drawRect &&
                margin(0, 1068, 1920, 1080).matches(arguments[0], {}),
          )
          ..something(
            (method, arguments) =>
                method == #drawRect &&
                margin(0, 10, shown.left, 1068).matches(arguments[0], {}),
          )
          ..something(
            (method, arguments) =>
                method == #drawRect &&
                margin(right, 10, 1920, 1068).matches(arguments[0], {}),
          ),
      );
      expect(fit, isNot(paints..drrect()));
    });

    testWidgets('with nothing covered adds no layer and no transform', (
      tester,
    ) async {
      await pump(tester, kWholePanel);
      final fit = tester.renderObject<RenderVisibleAreaFit>(
        find.byType(VisibleAreaFit),
      );
      expect(fit, isNot(paints..rect(color: SystemPalette.standard.covered)));
      expect(
        tester.getRect(find.byKey(const Key('page'))),
        const Rect.fromLTWH(0, 0, 1920, 1080),
      );
      final transform = Matrix4.identity();
      fit.applyPaintTransform(fit.child!, transform);
      expect(transform, Matrix4.identity());
    });

    testWidgets('a change of area keeps the state under it', (tester) async {
      await pump(tester, kWholePanel);
      final state = tester.state(find.byType(_Counter));
      await pump(tester, area);
      expect(tester.state(find.byType(_Counter)), same(state));
      await pump(tester, kWholePanel);
      expect(tester.state(find.byType(_Counter)), same(state));
    });
  });
}

class _Counter extends StatefulWidget {
  const new();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
