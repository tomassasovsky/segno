import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/console_leds/view/console_leds_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../settings/view/destination_harness.dart';

void main() {
  late DestinationHarness harness;
  late FakePedalLink link;

  setUp(() {
    resetSegnoNavigatorForTest();
    harness = DestinationHarness();
    link = FakePedalLink();
  });

  AppLocalizations l10n(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(Scaffold).first));

  /// Opens Setup > Displays with a talking board, after [light] (none: the
  /// board says nothing about a sensor). Console lights is its block.
  Future<void> openDisplays(
    WidgetTester tester, {
    PedalAmbientLight? light,
  }) async {
    await harness.pump(tester, pedalLink: link);
    link.hello();
    if (light != null) link.emit(AmbientLightMessage(light));
    await tester.pump();
    unawaited(openDisplaySettings());
    await tester.pumpAndSettle();
  }

  /// The board falls silent before the test ends, so the link's hello
  /// watchdog is not left running.
  Future<void> silence(WidgetTester tester) =>
      tester.pump(const Duration(seconds: 4));

  /// The Console lights block's help line.
  bool helpSays(WidgetTester tester, String words) => find
      .descendant(
        of: find.byKey(const Key('displays_block_lights')),
        matching: find.text(words),
      )
      .evaluate()
      .isNotEmpty;

  /// The words beside the lights' slider.
  String sliderWords(WidgetTester tester, String key) =>
      tester.widget<SetupSlider>(find.byKey(Key(key))).label;

  String rowValue(WidgetTester tester, String key) => tester
      .widgetList<Text>(
        find.descendant(of: find.byKey(Key(key)), matching: find.byType(Text)),
      )
      .last
      .data!;

  testWidgets('a board that says nothing of a sensor: Follow room light is '
      'off and the block says why; the sensor page says Not reported', (
    tester,
  ) async {
    await openDisplays(tester);
    final strings = l10n(tester);
    expect(helpSays(tester, strings.consoleLedsNoteNotReported), isTrue);
    await tester.ensureVisible(find.byKey(const Key('console_leds_automatic')));
    await tester.tap(find.byKey(const Key('console_leds_automatic')));
    await tester.pumpAndSettle();
    expect(harness.leds.state.settings.automatic, isFalse);
    // Fixed brightness, full, as the console has always been.
    expect(sliderWords(tester, 'console_leds_brightness'), '100%');

    await tester.tap(find.byKey(const Key('displays_console_leds')));
    await tester.pumpAndSettle();
    expect(
      rowValue(tester, 'console_leds_sensor_state'),
      strings.aboutNotReported,
    );
    expect(find.byKey(const Key('console_leds_reading')), findsNothing);
    // Back returns to Displays.
    await tester.tap(find.byKey(const Key('setup_leading')));
    await tester.pumpAndSettle();
    expect(find.byType(ConsoleLedsPage), findsNothing);
    await silence(tester);
  });

  testWidgets('no sensor on J22: Follow room light is unavailable and says '
      'so', (tester) async {
    await openDisplays(tester, light: PedalAmbientLight.none);
    final strings = l10n(tester);
    expect(helpSays(tester, strings.consoleLedsNoteNoSensor), isTrue);
    await tester.ensureVisible(find.byKey(const Key('console_leds_automatic')));
    await tester.tap(find.byKey(const Key('console_leds_automatic')));
    await tester.pumpAndSettle();
    expect(harness.leds.state.settings.automatic, isFalse);
    // The board stays at full, as it always was.
    expect(link.sent.whereType<LedLevelMessage>().map((m) => m.level).toSet(), {
      PedalLinkCodec.ledLevelFull,
    });
    await tester.tap(find.byKey(const Key('displays_console_leds')));
    await tester.pumpAndSettle();
    expect(
      rowValue(tester, 'console_leds_sensor_state'),
      strings.consoleLedsSensorNone,
    );
    await silence(tester);
  });

  testWidgets('a sensor: Follow room light with its offset, the live '
      'reading, and calibration', (tester) async {
    await openDisplays(
      tester,
      light: const PedalAmbientLight(
        sensor: PedalLightSensor.reading,
        level: 160,
      ),
    );
    final strings = l10n(tester);
    expect(helpSays(tester, strings.setupDisplaysLightsHelp), isTrue);
    await tester.ensureVisible(find.byKey(const Key('console_leds_automatic')));
    await tester.tap(find.byKey(const Key('console_leds_automatic')));
    await tester.pumpAndSettle();
    expect(harness.leds.state.settings.automatic, isTrue);
    expect(sliderWords(tester, 'console_leds_offset'), '0%');
    expect(helpSays(tester, strings.consoleLedsNoteAutomatic), isTrue);

    await tester.tap(find.byKey(const Key('displays_console_leds')));
    await tester.pumpAndSettle();
    expect(
      rowValue(tester, 'console_leds_reading'),
      strings.consoleLedsReadingValue(1024),
    );
    // The live reading moves the page.
    link.emit(
      const AmbientLightMessage(
        PedalAmbientLight(sensor: PedalLightSensor.reading, level: 20),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      rowValue(tester, 'console_leds_reading'),
      strings.consoleLedsReadingValue(2),
    );
    await tester.tap(find.byKey(const Key('console_leds_set_dark')));
    await tester.pumpAndSettle();
    expect(harness.leds.state.settings.darkReading, 20);
    expect((await harness.settings.loadConsoleLeds()).darkReading, 20);
    await silence(tester);
  });

  testWidgets('the slider previews while it moves and saves on release', (
    tester,
  ) async {
    await openDisplays(tester);
    SetupSlider slider() => tester.widget<SetupSlider>(
      find.byKey(const Key('console_leds_brightness')),
    );
    slider().onChanged!(0);
    // One pump delivers the cubit's state, the second rebuilds.
    await tester.pump();
    await tester.pump();
    expect(
      harness.leds.state.shown.brightness,
      ConsoleLedSettings.minBrightness,
    );
    expect((await harness.settings.loadConsoleLeds()).brightness, 1);
    expect(sliderWords(tester, 'console_leds_brightness'), '20%');
    slider().onChanged!(0.5);
    slider().onChangeEnd!(0.5);
    await tester.pumpAndSettle();
    expect((await harness.settings.loadConsoleLeds()).brightness, 0.6);
    await silence(tester);
  });

  testWidgets('a sensor at the top of its range asks for a smaller resistor', (
    tester,
  ) async {
    await openDisplays(
      tester,
      light: const PedalAmbientLight(
        sensor: PedalLightSensor.aboveRange,
        level: 188,
      ),
    );
    final strings = l10n(tester);
    expect(helpSays(tester, strings.consoleLedsNoteAboveRange), isTrue);
    expect(
      tester
          .widget<SetupBlock>(find.byKey(const Key('displays_block_lights')))
          .helpColor,
      SetupPalette.standard.amber,
    );
    await tester.tap(find.byKey(const Key('displays_console_leds')));
    await tester.pumpAndSettle();
    expect(
      rowValue(tester, 'console_leds_sensor_state'),
      strings.consoleLedsSensorAboveRange,
    );
    expect(ConsoleLedSettings.defaultBrightReading, lessThan(188));
    await silence(tester);
  });
}
