import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:screen_link_client/screen_link_client.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/touch_calibration/view/touch_calibration_page.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:touch_calibration_client/touch_calibration_client.dart';

import '../../../helpers/link_streams.dart';
import '../../view/destination_harness.dart';
import '../fake_touch_calibration_client.dart';

/// A Track display link that records what calibration drew on it.
class _RecordingLink extends NoopMainScreenLink with LinkStreams {
  bool linked = true;
  final shown = <({TouchPoint? target, String label})>[];

  @override
  Future<bool> showCalibrationTarget(
    TouchPoint? target, {
    String label = '',
  }) async {
    shown.add((target: target, label: label));
    return linked;
  }
}

void main() {
  late DestinationHarness harness;
  late FakeTouchCalibrationClient client;
  late _RecordingLink link;

  setUp(() {
    resetSegnoNavigatorForTest();
    client = FakeTouchCalibrationClient();
    link = _RecordingLink();
    harness = DestinationHarness()
      ..touch = client
      ..link = link;
  });

  AppLocalizations l10n(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(Scaffold).last));

  final target = find.byKey(const Key('touch_calibration_target'));

  Future<void> openCalibration(WidgetTester tester, String card) async {
    await harness.pump(tester);
    unawaited(openDisplaySettings());
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(Key('displays_calibrate_$card')));
    await tester.tap(find.byKey(Key('displays_calibrate_$card')));
    await tester.pumpAndSettle();
  }

  String text(WidgetTester tester, String key) =>
      tester.widget<AppText>(find.byKey(Key(key))).data!;

  testWidgets('Calibrate touch opens only when the console supports it', (
    tester,
  ) async {
    harness.touch = const UnsupportedTouchCalibrationClient();
    await harness.pump(tester);
    unawaited(openDisplaySettings());
    await tester.pumpAndSettle();
    // The rows stay, faded and without a way in.
    for (final key in ['displays_calibrate_main', 'displays_calibrate_track']) {
      expect(
        tester.widget<SetupLinkRow>(find.byKey(Key(key))).onTap,
        isNull,
        reason: key,
      );
    }
  });

  group('main display', () {
    testWidgets('four taps on the corner targets, a line drawn, then Keep, '
        'store the calibration', (tester) async {
      await openCalibration(tester, 'main');
      final strings = l10n(tester);
      expect(
        text(tester, 'touch_calibration_heading'),
        strings.touchCalibrationInstruction,
      );

      for (var i = 0; i < TouchCalibrationPage.mainTargets.length; i++) {
        expect(text(tester, 'touch_calibration_step'), '${i + 1} of 4');
        expect(
          find.byKey(const Key('touch_calibration_done')),
          findsNWidgets(i),
        );
        await tester.tapAt(tester.getCenter(target));
        await tester.pumpAndSettle();
      }

      expect(client.calls, ['read main', 'apply main']);
      expect(client.stored, isNull);
      // Taps that land on the targets fit the identity.
      final stored = client.inForce!;
      for (final (got, want) in [
        (stored.a, 1.0),
        (stored.b, 0.0),
        (stored.c, 0.0),
        (stored.d, 0.0),
        (stored.e, 1.0),
        (stored.f, 0.0),
      ]) {
        expect(got, closeTo(want, 1e-6));
      }
      expect(
        text(tester, 'touch_calibration_heading'),
        strings.touchCalibrationDrawInstruction,
      );
      expect(target, findsNothing);
      expect(find.text(strings.touchCalibrationKeepsOldIn(30)), findsOneWidget);

      // The dots follow the finger, one every 32 px of the line.
      final line = await tester.startGesture(const Offset(400, 300));
      for (var i = 1; i <= 6; i++) {
        await line.moveTo(Offset(400 + 32.0 * i, 300 + 20.0 * i));
      }
      await line.up();
      await tester.pump();
      expect(find.byKey(const Key('touch_calibration_dot')), findsNWidgets(7));

      await tester.tap(find.byKey(const Key('touch_calibration_keep')));
      await tester.pumpAndSettle();
      expect(find.byType(TouchCalibrationPage), findsNothing);
      expect(client.calls, ['read main', 'apply main', 'write main']);
      expect(client.stored, stored);
    });

    testWidgets('the main targets sit 120 px in from each corner, clockwise', (
      tester,
    ) async {
      await openCalibration(tester, 'main');
      for (final corner in const [
        Offset(120, 120),
        Offset(1800, 120),
        Offset(1800, 960),
        Offset(120, 960),
      ]) {
        expect(tester.getCenter(target), offsetMoreOrLessEquals(corner));
        await tester.tapAt(corner);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const Key('touch_calibration_restart')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('touch_calibration_cancel')));
      await tester.pumpAndSettle();
    });

    testWidgets('Start again in the test goes back to the targets; Cancel '
        'there reverts and leaves', (tester) async {
      await openCalibration(tester, 'main');
      for (var i = 0; i < 4; i++) {
        await tester.tapAt(tester.getCenter(target));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const Key('touch_calibration_restart')));
      await tester.pumpAndSettle();
      expect(text(tester, 'touch_calibration_step'), '1 of 4');
      await tester.tap(find.byKey(const Key('touch_calibration_cancel')));
      await tester.pumpAndSettle();
      expect(client.calls.last, 'restore main');
      expect(find.byType(TouchCalibrationPage), findsNothing);
    });

    testWidgets('the test running out reverts and leaves', (tester) async {
      await openCalibration(tester, 'main');
      for (var i = 0; i < 4; i++) {
        await tester.tapAt(tester.getCenter(target));
        await tester.pumpAndSettle();
      }
      // The line under the buttons counts down to the revert.
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.text(l10n(tester).touchCalibrationKeepsOldIn(29)),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 28));
      expect(find.byType(TouchCalibrationPage), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(client.calls.last, 'restore main');
      expect(find.byType(TouchCalibrationPage), findsNothing);
    });

    testWidgets('holds the calibration guard while the page is open', (
      tester,
    ) async {
      await openCalibration(tester, 'main');
      expect(harness.guards.active.map((op) => op.kind), [
        GuardKind.touchCalibration,
      ]);
      await tester.tap(find.byKey(const Key('touch_calibration_cancel')));
      await tester.pumpAndSettle();
      expect(harness.guards.active, isEmpty);
    });

    testWidgets('another touch calibration refuses it, and says so', (
      tester,
    ) async {
      final other = harness.guards.enter(
        GuardKind.touchCalibration,
        const GuardScope.internal(),
        purpose: 'touch calibration',
      );
      addTearDown(other.release);
      await openCalibration(tester, 'main');
      expect(
        text(tester, 'touch_calibration_heading'),
        l10n(tester).operationBusy(GuardKind.touchCalibration.name),
      );
      expect(target, findsNothing);
      expect(client.calls, isEmpty);
      await tester.tap(find.byKey(const Key('touch_calibration_cancel')));
      await tester.pumpAndSettle();
      expect(find.byType(TouchCalibrationPage), findsNothing);
      expect(client.calls, isEmpty);
    });
  });

  group('Track display', () {
    testWidgets('draws its targets on the Track display and measures the taps '
        'there', (tester) async {
      await openCalibration(tester, 'track');
      final strings = l10n(tester);
      expect(
        text(tester, 'touch_calibration_heading'),
        strings.touchCalibrationTrackInstruction,
      );
      expect(
        find.byKey(const Key('touch_calibration_track_mirror')),
        findsOneWidget,
      );
      expect(link.shown.single, (
        target: TouchCalibrationPage.captureTargets.first,
        label: '1 of 5',
      ));

      // A tap on this page's mirror is not a tap on the Track display.
      await tester.tapAt(tester.getCenter(target));
      await tester.pump();
      expect(text(tester, 'touch_calibration_step'), '1 of 5');

      for (final point in TouchCalibrationPage.captureTargets) {
        link.taps.add(point);
        await tester.pumpAndSettle();
      }
      expect(client.calls, ['read readout', 'apply readout']);
      expect(link.shown.last, (
        target: TouchCalibrationPage.testTargets.first,
        label: 'Test 1 of 3',
      ));

      await tester.tap(find.byKey(const Key('touch_calibration_keep')));
      await tester.pumpAndSettle();
      expect(find.byType(TouchCalibrationPage), findsNothing);
      expect(link.shown.last.target, isNull);
      expect(link.taps.hasListener, isFalse);
    });

    testWidgets('an unreachable Track display ends the calibration', (
      tester,
    ) async {
      link.linked = false;
      await openCalibration(tester, 'track');
      expect(find.byType(TouchCalibrationPage), findsNothing);
      expect(client.calls, ['read readout']);
    });
  });
}
