import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/audio_setup/view/device_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/settings.dart';
import 'package:segno/wifi/cubit/wifi_cubit.dart';

import 'destination_harness.dart';

void main() {
  late DestinationHarness harness;

  setUp(() {
    resetSegnoNavigatorForTest();
    harness = DestinationHarness();
  });

  Future<void> pump(
    WidgetTester tester, {
    Widget home = const SizedBox.shrink(),
    AudioSetupState audioState = const AudioSetupState(),
  }) => harness.pump(tester, home: home, audioState: audioState);

  /// The page's way back: a Setup page's back arrow, or the older pages'
  /// Back.
  Finder back() => find.byKey(const Key('setup_leading')).evaluate().isNotEmpty
      ? find.byKey(const Key('setup_leading'))
      : find.byKey(const Key('loop_settings_back'));

  AppLocalizations l10n(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(Scaffold).first));

  final opens = <String, (Future<void> Function(), Type)>{
    'Device': (openDeviceSettings, DevicePage),
    'Network': (openNetworkSettings, NetworkSettingsPage),
    'Displays': (openDisplaySettings, DisplaysSettingsPage),
    'Storage': (openStorageSettings, StorageSettingsPage),
    'Updates': (openUpdateSettings, UpdatesSettingsPage),
    'About': (openAboutSettings, AboutSettingsPage),
  };

  group('each destination', () {
    for (final MapEntry(key: name, value: (open, page)) in opens.entries) {
      testWidgets('$name opens once, Back leaves it and it opens again', (
        tester,
      ) async {
        await pump(tester);

        unawaited(open());
        unawaited(open());
        await tester.pumpAndSettle();
        expect(find.byType(page), findsOneWidget);
        // About, Device, Network, Displays, Storage and Updates have their
        // accepted pages; the others still host a tray body on the interim
        // panel.
        if (page != AboutSettingsPage &&
            page != DevicePage &&
            page != NetworkSettingsPage &&
            page != DisplaysSettingsPage &&
            page != StorageSettingsPage &&
            page != UpdatesSettingsPage) {
          expect(find.byKey(const Key('settings_destination_panel')), findsOne);
        }

        await tester.tap(back());
        await tester.pumpAndSettle();
        expect(find.byType(page), findsNothing);

        unawaited(open());
        await tester.pumpAndSettle();
        expect(find.byType(page), findsOneWidget);
      });
    }

    testWidgets('Stage leaves every page above the stage at once', (
      tester,
    ) async {
      await pump(tester);
      unawaited(openUpdateSettings());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('updates_controller_row')));
      await tester.pumpAndSettle();
      expect(find.byType(ControllerFirmwarePage), findsOneWidget);

      await tester.tap(find.byKey(const Key('loop_settings_stage')));
      await tester.pumpAndSettle();
      expect(find.byType(ControllerFirmwarePage), findsNothing);
      expect(find.byType(UpdatesSettingsPage), findsNothing);
    });

    testWidgets('the crumb names the page under SETTINGS', (tester) async {
      await pump(tester);
      unawaited(openDisplaySettings());
      await tester.pumpAndSettle();
      final strings = l10n(tester);
      expect(
        find.text(strings.settingsCrumb(strings.settingsDisplaysTitle)),
        findsOneWidget,
      );
      expect(find.text(strings.settingsDisplaysTitle), findsOneWidget);
    });
  });

  group('Device', () {
    testWidgets('is the SetupIO board: the interface, its rate and buffer, '
        'the delay, the click, the longest loop and the Signal rows; what a '
        'record press does and how long later tracks record live in Loop '
        'settings', (tester) async {
      await pump(tester);
      unawaited(openDeviceSettings());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('device_page')), findsOneWidget);
      for (final key in [
        'device_change_interface',
        'device_rate_48000',
        'device_buffer_128',
        'audio_measure',
        'audio_click_volume',
        'audio_max_loop_1',
        'io_input_setup',
        'audio_routing_row',
        'io_output_setup',
      ]) {
        expect(find.byKey(Key(key)), findsOneWidget, reason: key);
      }
      expect(find.byKey(const Key('audio_default_length_row')), findsNothing);
      expect(find.byKey(const Key('audio_quantize_row')), findsNothing);
      expect(find.byKey(const Key('audio_rec_dub_row')), findsNothing);
      expect(find.byKey(const Key('audio_auto_record_row')), findsNothing);
    });
  });

  group('Network', () {
    testWidgets('reads the radio only while open, and lets go on leave', (
      tester,
    ) async {
      await pump(tester);
      expect(harness.wifi.statusReads, 0);

      unawaited(openNetworkSettings());
      await tester.pumpAndSettle();
      expect(harness.wifi.statusReads, 1);
      expect(find.byKey(const Key('network_connection_card')), findsOneWidget);
      final cubit = BlocProvider.of<WifiCubit>(
        tester.element(find.byKey(const Key('network_connection_card'))),
      );

      await tester.tap(back());
      await tester.pumpAndSettle();
      expect(cubit.isClosed, isTrue);
    });
  });

  group('Storage and Updates', () {
    testWidgets('Storage is the SetupStorage page', (tester) async {
      await pump(tester);
      unawaited(openStorageSettings());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('storage_internal')), findsOneWidget);
      expect(find.byKey(const Key('storage_usb')), findsOneWidget);
      expect(find.byKey(const Key('storage_free_up')), findsOneWidget);
    });

    testWidgets('Updates is the accepted page and leads to About', (
      tester,
    ) async {
      await pump(tester);
      unawaited(openUpdateSettings());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('updates_status')), findsOneWidget);
      expect(isSegnoUpdatesSettingsOpen, isTrue);

      await tester.tap(find.byKey(const Key('updates_about_row')));
      await tester.pumpAndSettle();
      expect(find.byType(AboutSettingsPage), findsOneWidget);
      expect(find.byKey(const Key('about_this_console')), findsOneWidget);

      // About is a Setup page: back returns to Updates.
      await tester.tap(find.byKey(const Key('setup_leading')).last);
      await tester.pumpAndSettle();
      expect(find.byType(AboutSettingsPage), findsNothing);
      expect(isSegnoUpdatesSettingsOpen, isTrue);
    });
  });
}
