import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/appliance/power_off/power_goodbye.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/readout_face/readout_face.dart';
import 'package:segno/visualizer/waveform_window.dart';

const _views = ReadoutViews(
  shown: [ReadoutView.selectedTrack, ReadoutView.time],
);

void main() {
  group('WaveformWindowApp', () {
    late ValueNotifier<WaveformFrame> frame;
    late ValueNotifier<PerformanceReadout> readout;

    Future<void> pump(
      WidgetTester tester, {
      PerformanceReadout initial = const PerformanceReadout(),
      ValueChanged<ReadoutView>? onView,
      VoidCallback? onActivity,
    }) async {
      frame = ValueNotifier<WaveformFrame>((
        samples: Float32List(0),
        progress: 0,
        selectedTrack: '',
      ));
      readout = ValueNotifier<PerformanceReadout>(initial);
      addTearDown(frame.dispose);
      addTearDown(readout.dispose);
      await tester.pumpWidget(
        WaveformWindowApp(
          frame: frame,
          readout: readout,
          onView: onView,
          onActivity: onActivity ?? () {},
        ),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    }

    testWidgets('fills the panel with the readout face', (tester) async {
      await pump(tester);
      expect(find.byType(ReadoutFace), findsOneWidget);
      final panel = tester.getSize(find.byType(Scaffold));
      expect(tester.getSize(find.byType(ReadoutFace)), panel);
    });

    testWidgets('draws inside the visible area the readout carries', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(1024, 600)
        ..devicePixelRatio = 1.6;
      addTearDown(tester.view.reset);
      const covered = PerformanceReadout(
        visibleArea: (left: 0, top: 30, right: 0, bottom: 30),
      );
      await pump(tester, initial: PerformanceReadout.fromMap(covered.toMap()));
      final face = tester.getRect(find.byType(ReadoutFace));
      expect(face.top * 1.6, closeTo(30, 1e-6));
      expect(face.bottom * 1.6, closeTo(570, 1e-6));
      expect(face.center.dx * 1.6, closeTo(512, 1e-6));
    });

    testWidgets('PerformanceReadout.goodbye covers the panel with its face', (
      tester,
    ) async {
      await pump(
        tester,
        initial: const PerformanceReadout(
          goodbye: ReadoutGoodbye.safeToSwitchOff,
        ),
      );
      expect(
        find.byKey(const Key('readout_goodbye_safe_to_switch_off')),
        findsOneWidget,
      );
    });

    testWidgets('PerformanceReadout.brightness dims the panel in software', (
      tester,
    ) async {
      await pump(tester);
      expect(find.byType(ColorFiltered), findsNothing);
      readout.value = const PerformanceReadout(brightness: 0.3);
      await tester.pump();
      expect(
        find.ancestor(
          of: find.byType(ReadoutFace),
          matching: find.byType(ColorFiltered),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the power faces stay above the dim, and the readout is '
        'never remounted', (tester) async {
      await pump(tester, initial: const PerformanceReadout(brightness: 0.3));
      final face = tester.element(find.byType(ReadoutFace));
      Finder dimmed(Finder face) =>
          find.ancestor(of: face, matching: find.byType(ColorFiltered));

      readout.value = const PerformanceReadout(
        brightness: 0.3,
        goodbye: ReadoutGoodbye.safeToSwitchOff,
      );
      await tester.pump();
      expect(find.byType(ReadoutGoodbyeFace), findsOneWidget);
      expect(dimmed(find.byType(ReadoutGoodbyeFace)), findsNothing);

      readout.value = const PerformanceReadout(brightness: 0.3);
      await tester.pump();
      expect(tester.element(find.byType(ReadoutFace)), same(face));
    });

    testWidgets('draws in the readout palette, under a Material', (
      tester,
    ) async {
      await pump(tester);
      final context = tester.element(find.byType(ReadoutFace));
      expect(Theme.of(context).extension<SurfaceTheme>(), SurfaceTheme.readout);
      expect(
        find.ancestor(
          of: find.byType(ReadoutFace),
          matching: find.byType(Material),
        ),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a swipe left settles on the next view, and each touch is '
        'activity', (tester) async {
      final swipes = <ReadoutView>[];
      var touches = 0;
      await pump(
        tester,
        initial: const PerformanceReadout(views: _views),
        onView: swipes.add,
        onActivity: () => touches++,
      );
      final center = tester.getCenter(find.byType(ReadoutFace));
      await tester.flingFrom(center, const Offset(-300, 0), 1500);
      await tester.pumpAndSettle();
      expect(swipes, [ReadoutView.time]);
      expect(touches, 1);
    });

    testWidgets('a dimmed readout takes no swipe', (tester) async {
      final swipes = <ReadoutView>[];
      await pump(
        tester,
        initial: const PerformanceReadout(views: _views, dimmed: true),
        onView: swipes.add,
      );
      await tester.flingFrom(
        tester.getCenter(find.byType(ReadoutFace)),
        const Offset(-300, 0),
        1500,
      );
      await tester.pumpAndSettle();
      expect(swipes, isEmpty);
    });
  });
}
