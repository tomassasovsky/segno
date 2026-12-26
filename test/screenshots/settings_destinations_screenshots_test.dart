@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:console_facts_client/console_facts_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:screen_link_client/screen_link_client.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/console_leds/view/console_leds_page.dart';
import 'package:segno/session/session.dart';
import 'package:segno/settings/touch_calibration/view/touch_calibration_page.dart';
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:segno/visualizer/cubit/waveform_window_cubit.dart';
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:touch_calibration_client/touch_calibration_client.dart';
import 'package:update_repository/update_repository.dart';
import 'package:wifi_client/wifi_client.dart';

import '../helpers/link_streams.dart';
import '../helpers/screenshot_fonts.dart';
import '../helpers/text_fit.dart';
import '../settings/touch_calibration/fake_touch_calibration_client.dart';
import '../settings/view/destination_harness.dart';

/// Settings (pen `05 Loop setup / 01 Settings`) and the five interim
/// destinations, the tray's bodies in the shared Settings frame.
/// Renders only with `--update-goldens`, like the other suites here.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  setUp(resetSegnoNavigatorForTest);

  final pages = <String, Future<void> Function()>{
    'device': openDeviceSettings,
    'network': openNetworkSettings,
    'displays': openDisplaySettings,
    // Setup > Appearance (SEG-229), the Appearance board.
    'appearance': openAppearance,
    // Displays > the light sensor (#1564), on a board that reports none.
    'console_leds': () =>
        segnoNavigatorKey.currentState!.push(ConsoleLedsPage.route()),
    'storage': openStorageSettings,
    'updates': openUpdateSettings,
  };

  // Each page at Setup › Appearance › Text size › Large too (SEG-229), where
  // every text shows in full on the console's 1920 x 1080.
  for (final MapEntry(key: name, value: open) in pages.entries) {
    for (final large in const [false, true]) {
      final shotName = large ? '${name}_large' : name;
      testWidgets(shotName, (tester) async {
        await DestinationHarness().pump(tester, largeText: large);
        unawaited(open());
        await tester.pumpAndSettle();
        if (large) {
          expect(tester.takeException(), isNull);
          expect(await clippedTextsAtScrollEnds(tester), isEmpty);
        }
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/settings_$shotName.png'),
        );
      }, skip: !rendersScreenshots);
    }
  }

  // The Setup home with the SetupHome board's values on its tiles.
  testWidgets('home', (tester) async {
    final link = FakePedalLink();
    final harness = DestinationHarness();
    harness.wifi.reply = const WifiStatus(
      supported: true,
      enabled: true,
      connected: true,
      ssid: 'Home Wi-Fi',
    );
    await harness.pump(
      tester,
      pedalLink: link,
      factsClient: _BoardFactsClient(),
      looperState: const LooperState(
        transport: TransportState(
          tempoBpm: 128.47,
          tempoSource: TempoSource.external,
        ),
        status: EngineStatus(
          isConnected: true,
          devicePresent: true,
          inputChannels: 4,
        ),
        tracks: [
          Track(lanes: [Lane(inputChannel: 0)]),
          Track(channel: 1, lanes: [Lane(inputChannel: 1)]),
        ],
      ),
      sessionState: SessionState(
        sessions: [
          for (var i = 0; i < 41; i++)
            SessionSummary(id: 's-$i', name: 'Session $i'),
        ],
      ),
      updateState: UpdateState(
        supported: true,
        phase: UpdatePhase.upToDate,
        currentVersion: Version.parse('2.4.0'),
      ),
    );
    link.hello(firmwareMajor: 2, firmwareMinor: 10);
    await tester.pump();
    for (var i = 0; i < 12; i++) {
      await harness.presets.save(name: 'Sound $i', entries: const []);
    }
    await harness.brightness.setBrightness(DisplayRole.main, 0.8);
    unawaited(openSegnoSettings());
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_home.png'),
    );
    await tester.pump(const Duration(seconds: 4));
  }, skip: !rendersScreenshots);

  // The Setup home of a console online by cable alone (SEG-78).
  testWidgets('home_wired', (tester) async {
    final harness = DestinationHarness();
    harness.wifi.reply = const WifiStatus(
      supported: true,
      enabled: true,
      connected: false,
      wired: WiredStatus(connected: true, ip: '192.168.1.50'),
    );
    await harness.pump(tester);
    unawaited(openSegnoSettings());
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_home_wired.png'),
    );
    await tester.pump(const Duration(seconds: 4));
  }, skip: !rendersScreenshots);

  // Appearance › Setup opens as › Sheet: the home in a sheet over the
  // stage, where the SetupAltSheet board draws the sheet.
  testWidgets('home_sheet', (tester) async {
    setupSheetEnabled = true;
    await DestinationHarness(setupOpensAs: SetupOpensAs.sheet).pump(tester);
    unawaited(openSegnoSettings());
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_home_sheet.png'),
    );
    await tester.pump(const Duration(seconds: 4));
  }, skip: !rendersScreenshots);

  // Appearance › Setup opens as › Sheet (owner, 2026-12-21): every Setup
  // page laid out at full size inside the sheet, scrolling where it is
  // taller than the sheet. Loop, Pedals, MIDI, Inputs, Outputs, Pedal
  // colours and the USB update have theirs in their own suites, which
  // provide what those pages read.
  final sheetPages = <String, Future<void> Function()>{
    'device': openDeviceSettings,
    'network': openNetworkSettings,
    'displays': openDisplaySettings,
    'appearance': openAppearance,
    'storage': openStorageSettings,
    'updates': openUpdateSettings,
    'sounds': openSoundsSettings,
    'about': openAboutSettings,
    'controller_firmware': openControllerFirmware,
  };

  for (final MapEntry(key: name, value: open) in sheetPages.entries) {
    testWidgets('sheet_$name', (tester) async {
      setupSheetEnabled = true;
      await DestinationHarness(setupOpensAs: SetupOpensAs.sheet).pump(tester);
      unawaited(open());
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/settings_sheet_$name.png'),
      );
      await tester.pump(const Duration(seconds: 4));
    }, skip: !rendersScreenshots);
  }

  // Inputs and outputs when the factory effects could not be read: the
  // Routing row says so.
  testWidgets('device_effects_failed', (tester) async {
    await DestinationHarness().pump(tester, effectsFailed: true);
    unawaited(openDeviceSettings());
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_device_effects_failed.png'),
    );
  }, skip: !rendersScreenshots);

  // The stage while the readout's visible area is found on the readout.
  testWidgets('displays_calibrate_readout', (tester) async {
    final harness = DestinationHarness()
      ..touch = FakeTouchCalibrationClient()
      ..link = _LinkedReadout();
    await harness.pump(tester);
    segnoNavigatorKey.currentState!.push(
      TouchCalibrationPage.route(TouchScreen.readout),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/displays_calibrate_readout.png'),
    );
  }, skip: !rendersScreenshots);

  // The readout's touch calibration, as its taps leave it: taps that do not
  // line up, a missed test target with Keep still off, the three hit, and a
  // Keep that cannot be stored.
  testWidgets('displays_calibrate_readout_messages', (tester) async {
    final link = _LinkedReadout();
    final harness = DestinationHarness()
      ..touch = (FakeTouchCalibrationClient()..failWrite = true)
      ..link = link;
    await harness.pump(tester);
    segnoNavigatorKey.currentState!.push(
      TouchCalibrationPage.route(TouchScreen.readout),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Iterable<TouchPoint> points) async {
      for (final point in points) {
        link.taps.add(point);
        await tester.pumpAndSettle();
      }
    }

    Future<void> shot(String name) => expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/displays_calibrate_readout_$name.png'),
    );

    link.answers.add(true);
    await tester.pumpAndSettle();
    await tap([for (var i = 0; i < 5; i++) (x: 0.1 * i, y: 0.1 * i)]);
    await shot('fit_failed');
    await tap(TouchCalibrationPage.captureTargets);
    await tap([(x: 0.95, y: 0.05)]);
    await shot('missed');
    await tap(TouchCalibrationPage.testTargets);
    await shot('tested');
    await tester.tap(find.byKey(const Key('touch_calibration_keep')));
    await tester.pumpAndSettle();
    await shot('failed');
  }, skip: !rendersScreenshots);

  // The stage's own: the same two messages in the middle of its targets.
  testWidgets('displays_calibrate_stage_messages', (tester) async {
    final harness = DestinationHarness()
      ..touch = (FakeTouchCalibrationClient()..failWrite = true);
    await harness.pump(tester);
    segnoNavigatorKey.currentState!.push(
      TouchCalibrationPage.route(TouchScreen.main),
    );
    await tester.pumpAndSettle();
    Future<void> shot(String name) => expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/displays_calibrate_stage_$name.png'),
    );

    await tester.tap(find.byKey(const Key('visible_area_next')));
    await tester.pumpAndSettle();
    for (var i = 1; i <= 4; i++) {
      await tester.tapAt(Offset(96.0 * i, 54.0 * i));
      await tester.pumpAndSettle();
    }
    await shot('fit_failed');
    for (var i = 0; i < 4; i++) {
      await tester.tapAt(
        tester.getCenter(find.byKey(const Key('touch_calibration_target'))),
      );
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(const Key('touch_calibration_keep')));
    await tester.pumpAndSettle();
    await shot('failed');
  }, skip: !rendersScreenshots);

  // Displays after a calibration that was kept, then one that timed out.
  for (final large in const [false, true]) {
    final suffix = large ? '_large' : '';
    testWidgets('displays_calibrated$suffix', (tester) async {
      final harness = DestinationHarness()
        ..touch = FakeTouchCalibrationClient();
      await harness.pump(tester, largeText: large);
      unawaited(openDisplaySettings());
      await tester.pumpAndSettle();
      for (final name in const ['kept', 'timed_out']) {
        await tester.tap(find.byKey(const Key('displays_calibrate_main')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('visible_area_next')));
        await tester.pumpAndSettle();
        for (var i = 0; i < 4; i++) {
          await tester.tapAt(
            tester.getCenter(find.byKey(const Key('touch_calibration_target'))),
          );
          await tester.pumpAndSettle();
        }
        if (name == 'kept') {
          await tester.tap(find.byKey(const Key('touch_calibration_keep')));
        } else {
          await tester.pump(const Duration(seconds: 30));
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
            'goldens/settings_displays_calibration_$name$suffix.png',
          ),
        );
      }
    }, skip: !rendersScreenshots);
  }

  // Displays as the SetupDisplays board draws it: touch calibration on
  // offer and the lights following the room through a fitted sensor.
  testWidgets('displays_board', (tester) async {
    final link = FakePedalLink();
    final harness = DestinationHarness()..touch = FakeTouchCalibrationClient();
    await harness.pump(tester, pedalLink: link);
    link
      ..hello(firmwareMajor: 2, firmwareMinor: 10)
      ..emit(
        const AmbientLightMessage(
          PedalAmbientLight(sensor: PedalLightSensor.reading, level: 136),
        ),
      );
    await tester.pump();
    await harness.leds.setAutomatic(automatic: true);
    unawaited(openDisplaySettings());
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_displays_board.png'),
    );
    await tester.pump(const Duration(seconds: 4));
  }, skip: !rendersScreenshots);

  // Displays on the console, whose Stage block has no Keyboard shortcuts:
  // touch calibration on offer, unavailable, and with the readout unplugged.
  for (final (name, locale, large) in const [
    ('en', Locale('en'), false),
    ('es', Locale('es'), false),
    ('en_large', Locale('en'), true),
    ('es_large', Locale('es'), true),
  ]) {
    for (final touch in const ['offered', 'unavailable', 'unplugged']) {
      testWidgets('displays_console_${touch}_$name', (tester) async {
        final harness = DestinationHarness();
        if (touch != 'unavailable') {
          harness.touch = FakeTouchCalibrationClient();
        }
        if (touch == 'unplugged') harness.outputs.status['HDMI-A-2'] = false;
        await harness.pump(
          tester,
          isConsole: true,
          locale: locale,
          largeText: large,
        );
        unawaited(openDisplaySettings());
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
            'goldens/settings_displays_console_${touch}_$name.png',
          ),
        );
      }, skip: !rendersScreenshots);
    }
  }

  // Displays when the readout's window did not open: the failure in red
  // under Readout, with Try again beside the switch.
  testWidgets('displays_waveform_failed', (tester) async {
    await DestinationHarness().pump(
      tester,
      waveformState: const WaveformWindowState(openFailed: true),
    );
    unawaited(openDisplaySettings());
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_displays_waveform_failed.png'),
    );
  }, skip: !rendersScreenshots);

  // Console LEDs with a sensor seeing 23 lux, in Automatic.
  testWidgets('console_leds_sensor', (tester) async {
    final link = FakePedalLink();
    final harness = DestinationHarness();
    await harness.pump(tester, pedalLink: link);
    link
      ..hello(firmwareMajor: 2, firmwareMinor: 10)
      ..emit(
        const AmbientLightMessage(
          PedalAmbientLight(sensor: PedalLightSensor.reading, level: 136),
        ),
      );
    await tester.pump();
    await harness.leds.setAutomatic(automatic: true);
    segnoNavigatorKey.currentState!.push(ConsoleLedsPage.route());
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/settings_console_leds_sensor.png'),
    );
    // The board falls silent so its hello watchdog does not outlive the test.
    await tester.pump(const Duration(seconds: 4));
  }, skip: !rendersScreenshots);
}

/// The board's disk: 36 GB free of 59 GB.
class _BoardFactsClient extends FakeConsoleFactsClient {
  new() : super(latency: Duration.zero);

  @override
  Future<StorageReading> storage() async => (
    known: true,
    sessionBytes: 15000000000,
    captureBytes: 3000000000,
    pluginBytes: 1000000000,
    systemBytes: 4000000000,
    freeBytes: 36000000000,
    pluginCount: 0,
  );
}

class _LinkedReadout extends NoopMainScreenLink with LinkStreams {
  @override
  Future<bool> showCalibrationArea(PanelInsets area) async => true;

  @override
  Future<bool> showCalibrationTarget(
    TouchPoint? target, {
    String label = '',
  }) async => true;
}
