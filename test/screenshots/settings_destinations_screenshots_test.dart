@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:console_facts_client/console_facts_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/console_leds/view/console_leds_page.dart';
import 'package:segno/session/session.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:update_repository/update_repository.dart';
import 'package:wifi_client/wifi_client.dart';

import '../helpers/screenshot_fonts.dart';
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
    // Displays > Console LEDs (#1564), on a board that reports no sensor.
    'console_leds': () =>
        segnoNavigatorKey.currentState!.push(ConsoleLedsPage.route()),
    'storage': openStorageSettings,
    'updates': openUpdateSettings,
  };

  for (final MapEntry(key: name, value: open) in pages.entries) {
    testWidgets(name, (tester) async {
      await DestinationHarness().pump(tester);
      unawaited(open());
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/settings_$name.png'),
      );
    }, skip: !rendersScreenshots);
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
          tempoBpm: 84,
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
    link.hello(firmwareMajor: 2, firmwareMinor: 7);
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

  // Console LEDs with a sensor reading 1024 of 4095, in Automatic.
  testWidgets('console_leds_sensor', (tester) async {
    final link = FakePedalLink();
    final harness = DestinationHarness();
    await harness.pump(tester, pedalLink: link);
    link
      ..hello(firmwareMajor: 2, firmwareMinor: 7)
      ..emit(
        const AmbientLightMessage(
          PedalAmbientLight(sensor: PedalLightSensor.reading, level: 160),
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
