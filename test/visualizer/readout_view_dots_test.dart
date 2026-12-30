import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:screen_link_client/screen_link_client.dart';
import 'package:segno/visualizer/readout_face/readout_face_parts.dart';
import 'package:segno/visualizer/readout_screen.dart';

/// A port directory of its own, so a test plays the main screen's end.
class _Directory implements PortDirectory {
  final ports = <String, SendPort>{};

  @override
  SendPort? lookup(String name) => ports[name];

  @override
  void publish(String name, SendPort port) => ports[name] = port;
}

const _views = ReadoutViews(
  shown: [
    ReadoutView.selectedTrack,
    ReadoutView.tracks,
    ReadoutView.time,
    ReadoutView.levels,
  ],
);

void main() {
  group(ReadoutViewDots, () {
    late _Directory directory;
    late ReceivePort main;
    late ReadoutScreenRepository repository;

    /// Sends [message] from the main screen and waits for it to land.
    Future<void> send(WidgetTester tester, Map<String, Object?> message) async {
      await tester.runAsync(() async {
        directory.lookup(screenLinkReadoutPort)!.send(message);
        await pumpEventQueue();
      });
      await tester.pumpAndSettle();
    }

    Future<void> push(WidgetTester tester, PerformanceReadout readout) => send(
      tester,
      {'op': ScreenLinkOp.readout, 'seq': 1, 'readout': readout.toMap()},
    );

    /// The readout screen on the real link, shown and with [_views] on.
    Future<void> show(WidgetTester tester, {bool reduced = false}) async {
      tester.view
        ..physicalSize = const Size(1024, 600)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduced);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.runAsync(() async {
        directory = _Directory();
        main = ReceivePort()..listen((_) {});
        directory.publish(screenLinkMainPort, main.sendPort);
        repository = ReadoutScreenRepository(
          link: ReadoutScreenLink(directory: directory),
        )..start();
      });
      await tester.pumpWidget(ReadoutScreen(repository: repository));
      await send(tester, {'op': ScreenLinkOp.show});
      await push(tester, const PerformanceReadout(views: _views));
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(repository.dispose);
      main.close();
    }

    Future<void> swipe(WidgetTester tester, double dx) async {
      await tester.flingFrom(const Offset(512, 300), Offset(dx, 0), 1500);
      await tester.pumpAndSettle();
    }

    /// The dot that is lit, from 0.
    double lit(WidgetTester tester) {
      final dots = tester.widget<ReadoutViewDots>(find.byType(ReadoutViewDots));
      return dots.position % dots.count;
    }

    for (final reduced in [false, true]) {
      final motion = reduced ? 'reduced motion' : 'motion';

      testWidgets('light the view each swipe settles on, with nothing sent '
          'after it ($motion)', (tester) async {
        await show(tester, reduced: reduced);
        expect(lit(tester), 0);
        for (final view in [1, 2, 3, 0]) {
          await swipe(tester, -300);
          expect(lit(tester), view);
        }
        await swipe(tester, 300);
        expect(lit(tester), 3);
        await close(tester);
      });

      testWidgets('light the view a take-over began on, then the one the '
          'readout starts on ($motion)', (tester) async {
        await show(tester, reduced: reduced);
        await swipe(tester, -300);
        await push(
          tester,
          const PerformanceReadout(views: _views, countInBeatsLeft: 2),
        );
        expect(lit(tester), 1);
        await push(tester, const PerformanceReadout(views: _views));
        expect(lit(tester), 0);
        await close(tester);
      });
    }
  });
}
