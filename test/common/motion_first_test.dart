import 'dart:ui';

import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/motion_first.dart';

void main() {
  group(MotionFirst, () {
    Future<void> pump(WidgetTester tester) =>
        tester.pumpWidget(const MotionFirst(child: SizedBox.expand()));

    DartPerformanceMode? mode() =>
        SchedulerBinding.instance.debugGetRequestedPerformanceMode();

    testWidgets('puts memory off from a touch until things are at rest', (
      tester,
    ) async {
      await pump(tester);
      expect(mode(), isNull);
      final finger = await tester.startGesture(const Offset(9, 9));
      expect(mode(), DartPerformanceMode.latency);
      await tester.pump(MotionFirst.rest ~/ 2);
      await finger.up();
      await tester.pump(MotionFirst.rest * 0.9);
      expect(mode(), DartPerformanceMode.latency);
      await tester.pump(MotionFirst.rest);
      expect(mode(), isNull);
    });

    testWidgets('holds on through a long drag', (tester) async {
      await pump(tester);
      final finger = await tester.startGesture(const Offset(9, 9));
      for (var i = 0; i < 4; i++) {
        await tester.pump(MotionFirst.rest * 0.6);
        await finger.moveBy(const Offset(9, 0));
        expect(mode(), DartPerformanceMode.latency);
      }
      await finger.up();
      await tester.pump(MotionFirst.rest);
      expect(mode(), isNull);
    });

    testWidgets('leaves another request alone', (tester) async {
      final other = SchedulerBinding.instance.requestPerformanceMode(
        DartPerformanceMode.throughput,
      )!;
      await pump(tester);
      await tester.tapAt(const Offset(9, 9));
      expect(mode(), DartPerformanceMode.throughput);
      await tester.pump(MotionFirst.rest);
      expect(mode(), DartPerformanceMode.throughput);
      other.dispose();
    });

    testWidgets('lets go when it leaves', (tester) async {
      await pump(tester);
      await tester.tapAt(const Offset(9, 9));
      await tester.pumpWidget(const SizedBox());
      expect(mode(), isNull);
    });
  });
}
