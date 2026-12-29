import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/appliance/display_role.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/settings.dart';
import 'package:segno/settings/touch_calibration/view/touch_calibration_page.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/cubit/waveform_window_cubit.dart';

import '../../helpers/helpers.dart';
import '../touch_calibration/fake_touch_calibration_client.dart';
import 'destination_harness.dart';

class _RefusingStore extends FakeKeyValueStore {
  bool refuse = true;

  @override
  Future<void> setDouble(String key, double value) async {
    if (key.startsWith('ui.brightness') && refuse) {
      throw StateError('brightness storage unavailable');
    }
    await super.setDouble(key, value);
  }
}

void main() {
  late DestinationHarness harness;

  setUp(() {
    resetSegnoNavigatorForTest();
    harness = DestinationHarness();
  });

  AppLocalizations l10n(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(Scaffold).first));

  Finder slider(DisplayRole role) =>
      find.byKey(Key('displays_brightness_${role.name}'));
  String readout(WidgetTester tester, DisplayRole role) =>
      tester.widget<SetupSlider>(slider(role)).label;

  Future<void> openDisplays(
    WidgetTester tester, {
    WaveformWindowState waveformState = const WaveformWindowState(),
    bool isConsole = false,
  }) async {
    await harness.pump(
      tester,
      waveformState: waveformState,
      isConsole: isConsole,
    );
    unawaited(openDisplaySettings());
    await tester.pumpAndSettle();
  }

  void focusSlider(WidgetTester tester, DisplayRole role) => Focus.of(
    tester.element(
      find.descendant(
        of: slider(role),
        matching: find.byType(SetupSliderTrack),
      ),
    ),
  ).requestFocus();

  testWidgets('the SetupDisplays board: Readout and Stage side by side, '
      'then Dim when idle, Console lights and Touch', (tester) async {
    await openDisplays(tester);
    final strings = l10n(tester);
    final readoutBlock = tester.getRect(
      find.byKey(const Key('displays_block_track')),
    );
    final stage = tester.getRect(find.byKey(const Key('displays_block_main')));
    // The board's `1fr 1.4fr` columns, 12 apart, under the 112 band.
    expect(readoutBlock.left, 24);
    expect(readoutBlock.top, 112 + 14);
    expect(readoutBlock.width, 775);
    expect(stage.width, 1085);
    expect(stage.top, readoutBlock.top);
    expect(find.text(strings.setupDisplaysReadout), findsOneWidget);
    expect(find.text(strings.setupDisplaysStage), findsOneWidget);
    // Both screens plugged in: no status in either head.
    expect(find.byKey(const Key('displays_status_track')), findsNothing);
    expect(find.byKey(const Key('displays_status_main')), findsNothing);

    final dim = tester.getRect(find.byKey(const Key('displays_dim_0')));
    final lights = tester.getRect(
      find.byKey(const Key('displays_block_lights')),
    );
    expect(dim.top, greaterThan(readoutBlock.bottom));
    expect(lights.left, greaterThan(dim.right));
    expect(find.text(strings.setupDisplaysTouch), findsOneWidget);
    // Two brightness readouts at the 80% a fresh console starts on.
    expect(
      readout(tester, DisplayRole.track),
      strings.trayBrightnessPercent(80),
    );
    expect(
      readout(tester, DisplayRole.main),
      strings.trayBrightnessPercent(80),
    );
  });

  group('brightness', () {
    testWidgets('the whole travel is 20-100%, and each panel keeps its own', (
      tester,
    ) async {
      await openDisplays(tester);

      await tester.drag(slider(DisplayRole.track), const Offset(-4000, 0));
      await tester.pumpAndSettle();
      expect(harness.brightness.state.levelOf(DisplayRole.track), 0.2);
      expect(
        readout(tester, DisplayRole.track),
        l10n(tester).trayBrightnessPercent(20),
      );
      expect(
        await harness.settings.loadDisplayBrightness(DisplayRole.track),
        0.2,
      );
      // The other panel is untouched.
      expect(harness.brightness.state.levelOf(DisplayRole.main), 0.8);

      // Halfway along is halfway between the floor and full.
      await tester.tapAt(
        tester.getCenter(
          find.descendant(
            of: slider(DisplayRole.main),
            matching: find.byType(SetupSliderTrack),
          ),
        ),
      );
      await tester.pump(kDoubleTapTimeout);
      await tester.pumpAndSettle();
      expect(
        harness.brightness.state.levelOf(DisplayRole.main),
        closeTo(0.6, 0.01),
      );
      expect(harness.brightness.state.levelOf(DisplayRole.track), 0.2);
    });

    testWidgets('a double tap returns to 80%', (tester) async {
      await openDisplays(tester);
      await tester.drag(slider(DisplayRole.main), const Offset(4000, 0));
      await tester.pumpAndSettle();
      expect(harness.brightness.state.levelOf(DisplayRole.main), 1);

      await tester.tap(slider(DisplayRole.main));
      await tester.pump(kDoubleTapMinTime);
      await tester.tap(slider(DisplayRole.main));
      await tester.pumpAndSettle();
      expect(harness.brightness.state.levelOf(DisplayRole.main), 0.8);
      expect(
        await harness.settings.loadDisplayBrightness(DisplayRole.main),
        0.8,
      );
    });

    testWidgets('the encoder steps it by 5% and each step is saved', (
      tester,
    ) async {
      await openDisplays(tester);
      focusSlider(tester, DisplayRole.track);
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(harness.brightness.state.levelOf(DisplayRole.track), 0.7);
      expect(
        await harness.settings.loadDisplayBrightness(DisplayRole.track),
        0.7,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(harness.brightness.state.levelOf(DisplayRole.track), 0.75);

      // Back leaves the page.
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
      expect(find.byType(DisplaysSettingsPage), findsNothing);
    });

    testWidgets('a screen reader can increase and decrease it', (tester) async {
      final semantics = tester.ensureSemantics();
      await openDisplays(tester);
      final node = tester.getSemantics(slider(DisplayRole.main));
      expect(node.label, l10n(tester).trayBrightnessLabel);
      expect(node.value, l10n(tester).trayBrightnessPercent(80));
      expect(node.decreasedValue, l10n(tester).trayBrightnessPercent(75));
      node.owner!.performAction(node.id, SemanticsAction.decrease);
      await tester.pumpAndSettle();
      expect(harness.brightness.state.levelOf(DisplayRole.main), 0.75);
      semantics.dispose();
    });

    testWidgets('a brightness that did not save says so over the page, and '
        'the next change that saves clears it', (tester) async {
      final store = _RefusingStore();
      harness = DestinationHarness(store: store);
      await openDisplays(tester);

      await tester.drag(slider(DisplayRole.track), const Offset(-4000, 0));
      // Not a settle: that would run the message's time out.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // The level applies even though the write failed.
      expect(harness.brightness.state.levelOf(DisplayRole.track), 0.2);
      expect(
        harness.notices.state.message?.notice.id,
        '${AppNoticeId.brightnessSave}_${DisplayRole.track.name}',
      );

      store.refuse = false;
      await tester.drag(slider(DisplayRole.track), const Offset(4000, 0));
      await tester.pumpAndSettle();
      expect(
        await harness.settings.loadDisplayBrightness(DisplayRole.track),
        1,
      );
      await tester.pump(const Duration(seconds: 2));
      expect(harness.notices.state.message, isNull);
    });
  });

  group('presence', () {
    testWidgets('an unplugged readout says Not connected in its head', (
      tester,
    ) async {
      harness.outputs.status['HDMI-A-2'] = false;
      await openDisplays(tester);
      final strings = l10n(tester);
      expect(
        tester
            .widget<SetupStatus>(find.byKey(const Key('displays_status_track')))
            .label,
        strings.displaysNotConnected,
      );
      expect(find.byKey(const Key('displays_status_main')), findsNothing);
    });

    testWidgets('a screen plugged in while the page is open says so', (
      tester,
    ) async {
      harness.outputs.status['HDMI-A-2'] = false;
      await openDisplays(tester);
      harness.outputs.status['HDMI-A-2'] = true;
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(find.byKey(const Key('displays_status_track')), findsNothing);
    });

    testWidgets('Calibrate opens for a plugged-in screen, not for an '
        'unplugged one', (tester) async {
      harness
        ..touch = FakeTouchCalibrationClient()
        ..outputs.status['HDMI-A-2'] = false;
      await openDisplays(tester);
      SetupLinkRow row(String key) =>
          tester.widget<SetupLinkRow>(find.byKey(Key(key)));
      expect(row('displays_calibrate_track').onTap, isNull);
      expect(
        row('displays_calibrate_track').off,
        l10n(tester).displaysNotConnected,
      );
      expect(row('displays_calibrate_main').onTap, isNotNull);
      expect(row('displays_calibrate_main').off, isNull);

      await tester.ensureVisible(
        find.byKey(const Key('displays_calibrate_main')),
      );
      await tester.tap(find.byKey(const Key('displays_calibrate_main')));
      await tester.pumpAndSettle();
      expect(find.byType(TouchCalibrationPage), findsOneWidget);
    });

    testWidgets('a console that cannot calibrate offers neither row, and says '
        'so', (tester) async {
      await openDisplays(tester);
      final strings = l10n(tester);
      expect(
        find.text(strings.setupDisplaysCalibrateUnavailable),
        findsNWidgets(2),
      );
      expect(find.text(strings.setupDisplaysCalibrateHelp), findsNothing);
      for (final key in [
        'displays_calibrate_track',
        'displays_calibrate_main',
      ]) {
        expect(
          tester.widget<SetupLinkRow>(find.byKey(Key(key))).onTap,
          isNull,
          reason: key,
        );
      }
    });
  });

  group('Dim while idle', () {
    testWidgets('Never is chosen until a period is picked, and the pick is '
        'saved', (tester) async {
      await openDisplays(tester);
      final strings = l10n(tester);
      expect(find.text(strings.displaysDimNever), findsOneWidget);
      for (final minutes in const [2, 5, 10]) {
        expect(find.text(strings.displaysDimMinutes(minutes)), findsOneWidget);
      }

      await tester.ensureVisible(find.byKey(const Key('displays_dim_120')));
      await tester.tap(find.byKey(const Key('displays_dim_120')));
      await tester.pumpAndSettle();
      expect(harness.idle.state.seconds, 120);
      expect(await harness.settings.loadIdleDimSeconds(), 120);
      // The idle period is running; closing the owner stops it.
      unawaited(harness.idle.close());
    });
  });

  group('the settings the board does not draw', () {
    testWidgets('the switches and the refresh rate drive their settings', (
      tester,
    ) async {
      await openDisplays(tester);
      when(() => harness.waveform.setEnabled(value: any(named: 'value')))
          .thenAnswer((_) async {});
      when(() => harness.refresh.setHz(any())).thenAnswer((_) async {});

      await tester.tap(find.byKey(const Key('displays_waveform_switch')));
      verify(() => harness.waveform.setEnabled(value: false)).called(1);

      await tester.tap(find.byKey(const Key('displays_refresh_rate_30')));
      await tester.pumpAndSettle();
      verify(() => harness.refresh.setHz(30)).called(1);
    });

    testWidgets('the console leaves out Keyboard shortcuts and keeps the '
        'rest', (tester) async {
      await openDisplays(tester, isConsole: true);
      expect(find.byKey(const Key('displays_shortcuts')), findsNothing);
      expect(find.byKey(const Key('displays_waveform_switch')), findsOneWidget);
      expect(find.byKey(const Key('displays_refresh_rate')), findsOneWidget);
    });

    testWidgets('the shortcuts button opens the legend', (tester) async {
      await openDisplays(tester);
      await tester.tap(find.byKey(const Key('displays_shortcuts')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shortcutsHelp_dialog')), findsOneWidget);
    });

    testWidgets('the legend shows every shortcut at once, in two columns', (
      tester,
    ) async {
      await openDisplays(tester);
      await tester.tap(find.byKey(const Key('displays_shortcuts')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('shortcutsHelp_dialog')),
          matching: find.byType(Scrollable),
        ),
        findsNothing,
      );
      double left(String id) =>
          tester.getTopLeft(find.byKey(Key('shortcutDescription_$id'))).dx;
      expect(left('signal'), left('playStop'));
      expect(left('undoClearAll'), left('select'));
      expect(left('select'), greaterThan(left('playStop')));
    });

    testWidgets('a readout window that did not open says so in red, and '
        'offers a retry', (tester) async {
      await openDisplays(
        tester,
        waveformState: const WaveformWindowState(openFailed: true),
      );
      when(harness.waveform.retryOpen).thenReturn(null);
      expect(
        find.text(l10n(tester).waveformWindowFailedBanner),
        findsOneWidget,
      );
      expect(
        tester
            .widget<SetupBlock>(find.byKey(const Key('displays_block_track')))
            .helpColor,
        SetupPalette.standard.red,
      );
      await tester.tap(find.byKey(const Key('displays_waveform_retry')));
      verify(harness.waveform.retryOpen).called(1);
    });
  });

  testWidgets('focus reaches every control, so the encoder can', (
    tester,
  ) async {
    await openDisplays(tester);
    focusSlider(tester, DisplayRole.track);
    await tester.pump();

    final reached = <Key>{};
    const wanted = [
      Key('displays_brightness_track'),
      Key('displays_brightness_main'),
      Key('displays_dim_0'),
      Key('displays_dim_600'),
      Key('displays_waveform_switch'),
      Key('displays_refresh_rate_120'),
      Key('displays_shortcuts'),
      Key('console_leds_manual'),
      Key('displays_console_leds'),
    ];
    for (var i = 0; i < 45; i++) {
      final focused = FocusManager.instance.primaryFocus?.context;
      if (focused != null) {
        for (final key in wanted) {
          final owner = find.byKey(key);
          if (find
                  .ancestor(
                    of: find.byElementPredicate((e) => e == focused),
                    matching: owner,
                  )
                  .evaluate()
                  .isNotEmpty ||
              find
                  .descendant(
                    of: owner,
                    matching: find.byElementPredicate((e) => e == focused),
                  )
                  .evaluate()
                  .isNotEmpty) {
            reached.add(key);
          }
        }
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(reached, containsAll(wanted));
  });

  testWidgets('a console lights drag cut short leaves the lights as saved', (
    tester,
  ) async {
    await openDisplays(tester);
    final saved = harness.leds.state.settings;
    final track = find.descendant(
      of: find.byKey(const Key('console_leds_brightness')),
      matching: find.byType(SetupSliderTrack),
    );
    await tester.ensureVisible(track);
    await tester.pumpAndSettle();
    final finger = await tester.startGesture(tester.getCenter(track));
    await finger.moveBy(const Offset(-120, 0));
    await tester.pump();
    expect(harness.leds.state.draft, isNotNull);

    // The page goes away under the finger.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(harness.leds.state.draft, isNull);
    expect(harness.leds.state.shown, saved);
    await finger.cancel();
    // Lets the double-tap window close.
    await tester.pump(const Duration(seconds: 1));
  });
}
