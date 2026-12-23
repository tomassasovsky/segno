import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:screen_link_client/screen_link_client.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/touch_calibration/view/touch_calibration_page.dart';
import 'package:segno/settings/touch_calibration/view/visible_area_step.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';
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

  final shownAreas = <PanelInsets>[];

  @override
  Future<bool> showCalibrationArea(PanelInsets area) async {
    shownAreas.add(area);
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

  /// Answers that the whole line is in view.
  Future<void> seeArea(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('visible_area_next')));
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

  testWidgets('the Displays page says under the row whether the calibration '
      'was kept or timed out, until another starts or the page closes', (
    tester,
  ) async {
    await openCalibration(tester, 'main');
    final strings = l10n(tester);
    String sub(String card) => tester
        .widget<SetupLinkRow>(find.byKey(Key('displays_calibrate_$card')))
        .sub!;
    Future<void> capture() async {
      await seeArea(tester);
      for (var i = 0; i < 4; i++) {
        await tester.tapAt(tester.getCenter(target));
        await tester.pumpAndSettle();
      }
    }

    Future<void> calibrate() async {
      await tester.tap(find.byKey(const Key('displays_calibrate_main')));
      await tester.pumpAndSettle();
    }

    await capture();
    await tester.tap(find.byKey(const Key('touch_calibration_keep')));
    await tester.pumpAndSettle();
    expect(sub('main'), 'Calibration kept');
    expect(sub('track'), strings.setupDisplaysCalibrateHelp);

    await calibrate();
    await capture();
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(
      sub('main'),
      'Calibration timed out. Your previous calibration is kept.',
    );

    // One the player left says nothing, and took the old line with it.
    await calibrate();
    await tester.tap(find.byKey(const Key('visible_area_cancel')));
    await tester.pumpAndSettle();
    expect(sub('main'), strings.setupDisplaysCalibrateHelp);
  });

  testWidgets('a countdown that ends under a sheet closes the calibration, '
      'not the sheet', (tester) async {
    await openCalibration(tester, 'main');
    await seeArea(tester);
    for (var i = 0; i < 4; i++) {
      await tester.tapAt(tester.getCenter(target));
      await tester.pumpAndSettle();
    }
    final page = tester.element(find.byType(TouchCalibrationView));
    showDialog<bool>(
      context: page,
      useRootNavigator: false,
      builder: (_) => const Text('power options'),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();

    expect(find.text('power options'), findsOneWidget);
    expect(
      find.byType(TouchCalibrationView, skipOffstage: false),
      findsNothing,
    );
    expect(
      find.text(l10n(tester).setupDisplaysCalibrationTimedOut),
      findsOneWidget,
    );
  });

  group('main display', () {
    testWidgets('four taps on the corner targets, a line drawn, then Keep, '
        'store the calibration', (tester) async {
      await openCalibration(tester, 'main');
      await seeArea(tester);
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
      await seeArea(tester);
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
      await seeArea(tester);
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

    testWidgets('taps that do not line up say so and start over', (
      tester,
    ) async {
      await openCalibration(tester, 'main');
      await seeArea(tester);
      for (var i = 1; i <= 4; i++) {
        await tester.tapAt(Offset(96.0 * i, 54.0 * i));
        await tester.pumpAndSettle();
      }
      expect(
        text(tester, 'touch_calibration_heading'),
        'Touches did not line up. Tap each target again.',
      );
      expect(text(tester, 'touch_calibration_step'), '1 of 4');
    });

    testWidgets('a failed Keep says so, and Start again goes back to the '
        'targets', (tester) async {
      client.failWrite = true;
      await openCalibration(tester, 'main');
      await seeArea(tester);
      for (var i = 0; i < 4; i++) {
        await tester.tapAt(tester.getCenter(target));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const Key('touch_calibration_keep')));
      await tester.pumpAndSettle();
      expect(
        text(tester, 'touch_calibration_heading'),
        'The calibration could not be saved.',
      );
      await tester.tap(find.byKey(const Key('touch_calibration_restart')));
      await tester.pumpAndSettle();
      expect(text(tester, 'touch_calibration_step'), '1 of 4');
      // Undone, then read again: the taps are measured through what is there.
      expect(client.calls.reversed.take(2), ['read main', 'restore main']);
    });

    testWidgets('the test running out reverts and leaves', (tester) async {
      await openCalibration(tester, 'main');
      await seeArea(tester);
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
      await seeArea(tester);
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

  group('visible area', () {
    final line = find.byKey(const Key('visible_area_line'));
    VisibleArea lineAt(WidgetTester tester) =>
        (tester.widget<CustomPaint>(line).painter! as VisibleAreaLinePainter)
            .area;

    testWidgets('an arrow moves its side the way it points: once for a tap, '
        'on and on while held', (tester) async {
      await openCalibration(tester, 'main');
      Finder arrow(String name) => find.byKey(Key('visible_area_$name'));
      await tester.tap(arrow('left_right'));
      await tester.pump();
      await tester.tap(arrow('right_left'));
      await tester.pump();
      await tester.tap(arrow('bottom_up'));
      await tester.pump();
      expect(lineAt(tester), (left: 1, top: 0, right: 1, bottom: 1));
      // Already at the panel's edge.
      await tester.tap(arrow('top_up'));
      await tester.pump();
      expect(lineAt(tester).top, 0);

      final hold = await tester.startGesture(
        tester.getCenter(arrow('top_down')),
      );
      await tester.pump(const Duration(milliseconds: 390));
      expect(lineAt(tester).top, 0);
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      final first = lineAt(tester).top;
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      final second = lineAt(tester).top - first;
      expect(first, greaterThan(2));
      expect(second, greaterThan(first));
      await hold.up();
      await tester.pump(const Duration(seconds: 1));
      expect(lineAt(tester).top, first + second);
      await tester.tap(find.byKey(const Key('visible_area_cancel')));
      await tester.pumpAndSettle();
      expect(find.byType(TouchCalibrationPage), findsNothing);
      expect(harness.areas.state.areaOf(DisplayRole.main), kWholePanel);
    });

    testWidgets('the main display is given the whole panel until its page has '
        'gone, then draws in the kept area', (tester) async {
      const old = (left: 20, top: 20, right: 20, bottom: 20);
      await harness.settings.saveVisibleArea(DisplayRole.main, old);
      await openCalibration(tester, 'main');
      expect(lineAt(tester), old);
      expect(harness.areas.state.main, kWholePanel);
      await tester.tap(find.byKey(const Key('visible_area_left_left')));
      await tester.pump();
      await seeArea(tester);
      for (var i = 0; i < 4; i++) {
        await tester.tapAt(tester.getCenter(target));
        await tester.pumpAndSettle();
      }
      expect(harness.areas.state.areaOf(DisplayRole.main), old);
      await tester.tap(find.byKey(const Key('touch_calibration_keep')));
      await tester.pumpAndSettle();
      const kept = (left: 19, top: 20, right: 20, bottom: 20);
      expect(harness.areas.state.main, kept);
      expect(await harness.settings.loadVisibleArea(DisplayRole.main), kept);
      // The taps were true, so the panel's calibration is the identity.
      expect(client.stored!.a, closeTo(1, 1e-6));
      expect(client.stored!.c, closeTo(0, 1e-6));
      expect(client.stored!.f, closeTo(0, 1e-6));
    });
  });

  group('Track display', () {
    testWidgets('draws its targets on the Track display and measures the taps '
        'there', (tester) async {
      await openCalibration(tester, 'track');
      final strings = l10n(tester);
      expect(
        text(tester, 'touch_calibration_heading'),
        strings.visibleAreaTrackQuestion,
      );
      expect(link.shownAreas, [kWholePanel]);
      link.areas.add((left: 0, top: 8, right: 0, bottom: 8));
      await tester.pumpAndSettle();
      expect(link.shownAreas.last.top, 8);
      link.areas.add(kWholePanel);
      link.answers.add(true);
      await tester.pumpAndSettle();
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
      expect(text(tester, 'touch_calibration_countdown'), 'Reverts in 30 s');

      // Keep is off until the third target is hit, and says what it needs.
      SetupButton keep() => tester.widget<SetupButton>(
        find.byKey(const Key('touch_calibration_keep')),
      );
      expect(keep().onTap, isNull);
      expect(
        text(tester, 'touch_calibration_note'),
        'Tap all 3 test targets to keep.',
      );
      link.taps.add((x: 0.95, y: 0.05));
      await tester.pumpAndSettle();
      expect(
        text(tester, 'touch_calibration_heading'),
        'Touch missed the target. Try again or start over.',
      );
      for (final point in TouchCalibrationPage.testTargets) {
        expect(keep().onTap, isNull);
        link.taps.add(point);
        await tester.pumpAndSettle();
      }
      expect(
        text(tester, 'touch_calibration_heading'),
        strings.touchCalibrationTestDone,
      );
      expect(
        text(tester, 'touch_calibration_note'),
        strings.touchCalibrationPrevious,
      );

      await tester.tap(find.byKey(const Key('touch_calibration_keep')));
      await tester.pumpAndSettle();
      expect(find.byType(TouchCalibrationPage), findsNothing);
      expect(link.shown.last.target, isNull);
      expect(link.taps.hasListener, isFalse);
    });

    testWidgets('taps that do not line up say so and start over; a failure '
        'names its step, with Start again', (tester) async {
      await openCalibration(tester, 'track');
      link.answers.add(true);
      await tester.pumpAndSettle();
      for (var i = 0; i < TouchCalibrationPage.captureTargets.length; i++) {
        link.taps.add((x: 0.1 * i, y: 0.1 * i));
        await tester.pumpAndSettle();
      }
      expect(
        text(tester, 'touch_calibration_heading'),
        'Touches did not line up. Tap each target again.',
      );
      expect(text(tester, 'touch_calibration_step'), '1 of 5');

      client.failApply = true;
      for (final point in TouchCalibrationPage.captureTargets) {
        link.taps.add(point);
        await tester.pumpAndSettle();
      }
      expect(
        text(tester, 'touch_calibration_heading'),
        'The calibration could not be applied.',
      );
      await tester.tap(find.byKey(const Key('touch_calibration_restart')));
      await tester.pumpAndSettle();
      expect(text(tester, 'touch_calibration_step'), '1 of 5');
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
