import 'dart:async';

import 'package:companion_repository/companion_repository.dart';
import 'package:console_facts_client/console_facts_client.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/companion/view/companion_settings_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/network_settings_page.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/wifi/cubit/wifi_cubit.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:wifi_client/wifi_client.dart';
import 'package:wifi_repository/wifi_repository.dart';

import '../../companion/helpers/fake_companion_server.dart';
import '../../helpers/helpers.dart';
import '../../helpers/standard_palettes.dart';

/// A radio with just enough behaviour to drive the page through pen 29's
/// eight screens.
class _PageWifiClient implements WifiClient {
  new({
    this.supported = true,
    this.enabled = true,
    this.connectedSsid = 'HomeNet',
  });

  final bool supported;
  bool enabled;
  String connectedSsid;

  /// The network NetworkManager is joining by itself, if any.
  String joiningSsid = '';

  /// What the helper's monitor announces.
  final monitor = StreamController<void>.broadcast();

  /// How many scans ran.
  int scans = 0;
  String lastSsid = 'HomeNet';
  final autoConnect = <String, bool>{'HomeNet': true, 'Old Studio': true};
  List<WifiNetwork> networks = const [
    WifiNetwork(ssid: 'HomeNet', signal: -40, secured: true, saved: true),
    WifiNetwork(ssid: 'Studio 5G', signal: -45, secured: true),
    WifiNetwork(ssid: 'Cafe Free', signal: -71, secured: false),
    WifiNetwork(
      ssid: 'Old Studio',
      signal: 0,
      secured: true,
      saved: true,
      inRange: false,
    ),
  ];

  final joined = <(String, String?)>[];
  final forgotten = <String>[];
  final autoConnectCalls = <(String, bool)>[];
  int disconnects = 0;
  bool internet = true;

  /// Thrown by the next [connect], once.
  Object? connectError;

  /// Every [connect] call, failed ones included.
  int connectCalls = 0;

  /// Holds [connect] open until completed.
  Completer<void>? connectGate;

  @override
  bool get isSupported => supported;

  /// Holds [status] open until completed; an error fails the read.
  Completer<void>? statusGate;

  @override
  Future<WifiStatus> status() async {
    final gate = statusGate;
    if (gate != null) await gate.future;
    if (!supported) return WifiStatus.unsupported;
    final up = enabled && connectedSsid.isNotEmpty;
    final joining = enabled && !up && joiningSsid.isNotEmpty;
    return WifiStatus(
      supported: true,
      enabled: enabled,
      connected: up,
      connecting: joining,
      ssid: up
          ? connectedSsid
          : joining
          ? joiningSsid
          : '',
      ip: up ? '10.0.0.4' : '',
      signal: up ? -40 : 0,
      autoConnect: Map.of(autoConnect),
      lastSsid: lastSsid,
      wired: wired,
    );
  }

  @override
  Future<List<WifiNetwork>> scan() async {
    scans++;
    return enabled ? networks : const [];
  }

  @override
  Stream<void> changes() => monitor.stream;

  @override
  Future<void> connect(String ssid, {String? psk}) async {
    connectCalls++;
    final gate = connectGate;
    if (gate != null) await gate.future;
    final error = connectError;
    if (error != null) {
      connectError = null;
      Error.throwWithStackTrace(error, StackTrace.current);
    }
    joined.add((ssid, psk));
    connectedSsid = ssid;
    lastSsid = ssid;
    autoConnect.putIfAbsent(ssid, () => true);
  }

  @override
  Future<void> disconnect() async {
    disconnects++;
    connectedSsid = '';
  }

  @override
  Future<void> forget(String ssid) async {
    forgotten.add(ssid);
    autoConnect.remove(ssid);
    if (connectedSsid == ssid) connectedSsid = '';
  }

  @override
  Future<void> setEnabled({required bool enabled}) async =>
      this.enabled = enabled;

  @override
  Future<void> setAutoConnect(String ssid, {required bool enabled}) async {
    autoConnectCalls.add((ssid, enabled));
    autoConnect[ssid] = enabled;
  }

  @override
  Future<void> changePassword(String ssid, String psk) async {}

  @override
  Future<bool> checkConnectivity() async => internet;

  /// The Ethernet port, null with no cable in it.
  WiredStatus? wired;
  bool wiredInternet = true;

  @override
  Future<bool> checkWiredConnectivity() async => wiredInternet;

  @override
  Future<void> holdReconnects({required bool hold}) async {}
}

ThemeData _theme() => ThemeData(
  brightness: Brightness.dark,
  extensions: [
    ...standardPalettes,
    SurfaceTheme.dark,
    routingGraphThemeFromSurface(SurfaceTheme.dark),
    SpacingTheme.standard,
    NoticeTheme.standard,
  ],
);

void main() {
  Future<_PageWifiClient> pumpPage(
    WidgetTester tester, {
    _PageWifiClient? client,
    ConsoleFactsClient? facts,
    CompanionRepository? companion,
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final wifi = client ?? _PageWifiClient();
    final consoleFacts = ConsoleFactsCubit(
      facts: ConsoleFactsRepository(
        client: facts ?? FakeConsoleFactsClient(latency: Duration.zero),
      ),
      settings: SettingsRepository(store: FakeKeyValueStore()),
    );
    addTearDown(() => unawaited(consoleFacts.close()));
    await consoleFacts.load();
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider(create: (_) => WifiRepository(client: wifi)),
          if (companion != null) RepositoryProvider.value(value: companion),
        ],
        // Above the navigator, for the page that Network leads to.
        child: BlocProvider.value(
          value: consoleFacts,
          child: MaterialApp(
            navigatorKey: segnoNavigatorKey,
            theme: _theme(),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            // The progress bar sweeps while a join runs; held still, a settled
            // pump means the page is idle rather than mid-animation.
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: const NetworkSettingsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return wifi;
  }

  Finder row(String ssid) => find.byKey(Key('network_row_$ssid'));

  /// The Wi-Fi block's button: Manage while connected, Reconnect when lost.
  Finder action() => find.byKey(const Key('network_card_action'));

  String cardText(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(Key(key))).data!;

  Future<void> type(WidgetTester tester, String text) async {
    for (final key in text.split('')) {
      await tester.tap(find.widgetWithText(GestureDetector, key).first);
      await tester.pump();
    }
  }

  Future<void> submitPassword(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('keyboard_action')));
    await tester.pump();
  }

  group('29/01 connected', () {
    testWidgets('the card names the network, its status and IP, and Manage', (
      tester,
    ) async {
      await pumpPage(tester);

      expect(
        tester
            .widget<Semantics>(
              find
                  .descendant(
                    of: find.byKey(const Key('network_wifi_switch')),
                    matching: find.byType(Semantics),
                  )
                  .first,
            )
            .properties
            .toggled,
        isTrue,
      );
      expect(cardText(tester, 'network_card_title'), 'HomeNet');
      expect(find.text('Connected. Address 10.0.0.4'), findsOneWidget);
      expect(tester.widget<SetupMorphButton>(action()).label, 'Manage');
    });

    testWidgets('the list leaves out the connected network, saved first', (
      tester,
    ) async {
      await pumpPage(tester);

      expect(row('HomeNet'), findsNothing);
      final top = [
        'Old Studio',
        'Studio 5G',
        'Cafe Free',
      ].map((ssid) => tester.getTopLeft(row(ssid)).dy).toList();
      expect(top, orderedEquals([...top]..sort()));
      expect(find.text('Saved. Not in range'), findsOneWidget);
    });
  });

  group('29/02-04 joining', () {
    testWidgets('a secured network asks for its password and joins with it', (
      tester,
    ) async {
      final client = await pumpPage(tester);

      await tester.tap(row('Studio 5G'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('network_password_sheet')), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const Key('network_password_value')))
            .data,
        isEmpty,
      );
      expectKnobReachesEveryTap(tester);

      await type(tester, 'segno123');
      // Masked until Show.
      expect(find.text('••••••••'), findsOneWidget);
      await tester.tap(find.byKey(const Key('keyboard_reveal')));
      await tester.pump();
      expect(find.text('segno123'), findsOneWidget);

      await submitPassword(tester);
      await tester.pumpAndSettle();
      expect(client.joined, [('Studio 5G', 'segno123')]);
      expect(find.byKey(const Key('network_password_sheet')), findsNothing);
      expect(cardText(tester, 'network_card_title'), 'Studio 5G');
    });

    testWidgets("the sheet enforces WPA2's 8-character floor itself", (
      tester,
    ) async {
      final client = await pumpPage(tester);

      await tester.tap(row('Studio 5G'));
      await tester.pumpAndSettle();
      await type(tester, 'abc');
      await submitPassword(tester);
      await tester.pumpAndSettle();

      expect(
        find.text('A WPA2 passphrase is at least 8 characters.'),
        findsOneWidget,
      );
      expect(client.joined, isEmpty);
    });

    testWidgets('Connecting shows progress, the fallback, and Cancel', (
      tester,
    ) async {
      final client = _PageWifiClient()..connectGate = Completer<void>();
      await pumpPage(tester, client: client);

      await tester.tap(row('Studio 5G'));
      await tester.pumpAndSettle();
      await type(tester, 'segno123');
      await submitPassword(tester);
      await tester.pump();
      await tester.pump();

      expect(
        find.byKey(const Key('network_connecting_dialog')),
        findsOneWidget,
      );
      expect(find.text('Connecting to Studio 5G'), findsOneWidget);
      expect(
        find.text('If this fails, Segno reconnects to HomeNet.'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('network_connecting_cancel')));
      await tester.pump();
      client.connectGate!.complete();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('network_connecting_dialog')), findsNothing);
      // Cancel takes the link down, which ends the helper's activation.
      expect(client.disconnects, 1);
      // The join went through anyway: it is undone, and HomeNet is back.
      expect(client.forgotten, ['Studio 5G']);
      expect(client.joined.last, ('HomeNet', null));
      expect(find.text('HomeNet'), findsWidgets);
    });

    testWidgets(
      'a key the access point refused reopens the sheet, and the network '
      'that came back is not dropped again',
      (tester) async {
        final client = _PageWifiClient()
          ..connectError = const WifiHelperException(
            'segno-wifi-ctl: join failed: wrong-password',
            restored: 'HomeNet',
            join: WifiJoinError.wrongPassword,
          );
        await pumpPage(tester, client: client);

        await tester.tap(row('Studio 5G'));
        await tester.pumpAndSettle();
        await type(tester, 'wrongpass');
        await submitPassword(tester);
        await tester.pumpAndSettle();

        expect(client.connectCalls, 1);
        expect(client.disconnects, 0);
        expect(
          find.descendant(
            of: find.byKey(const Key('network_password_sheet')),
            matching: find.text('Incorrect password. Try again.'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('the dialog closes on its own when the join lands', (
      tester,
    ) async {
      final client = _PageWifiClient()..connectGate = Completer<void>();
      await pumpPage(tester, client: client);

      await tester.tap(row('Cafe Free'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('network_connect')));
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const Key('network_connecting_dialog')),
        findsOneWidget,
      );

      client.connectGate!.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('network_connecting_dialog')), findsNothing);
      expect(client.joined, [('Cafe Free', null)]);
    });

    testWidgets('a wrong password reopens the sheet saying so', (tester) async {
      final client = _PageWifiClient()
        ..connectError = const WifiHelperException(
          'segno-wifi-ctl: join failed: wrong-password',
          join: WifiJoinError.wrongPassword,
        );
      await pumpPage(tester, client: client);

      await tester.tap(row('Studio 5G'));
      await tester.pumpAndSettle();
      await type(tester, 'wrongpass');
      await submitPassword(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('network_password_sheet')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('network_password_sheet')),
          matching: find.text('Incorrect password. Try again.'),
        ),
        findsOneWidget,
      );
      // The field starts empty again: a password never outlives its sheet.
      expect(
        tester
            .widget<Text>(find.byKey(const Key('network_password_value')))
            .data,
        isEmpty,
      );

      await type(tester, 'segno123');
      await submitPassword(tester);
      await tester.pumpAndSettle();
      expect(client.joined, [('Studio 5G', 'segno123')]);
    });

    // 2026-11-17: a WiFi 6 router timed out the 802.11 authentication and
    // the page said "Incorrect password", so the owner forgot two good
    // networks (#1817).
    testWidgets('a failed connection after a typed key does not blame it', (
      tester,
    ) async {
      const failed = WifiHelperException(
        'segno-wifi-ctl: join failed: no-connection',
        join: WifiJoinError.noConnection,
        restored: 'HomeNet',
      );
      final client = _PageWifiClient()..connectError = failed;
      await pumpPage(tester, client: client);

      await tester.tap(row('Studio 5G'));
      await tester.pumpAndSettle();
      await type(tester, 'goodpass');
      await submitPassword(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('network_password_sheet')), findsNothing);
      expect(find.textContaining('password'), findsNothing);
      expect(find.text('Couldn’t connect to Studio 5G.'), findsOneWidget);

      // Try again joins with the key that was typed, with no sheet.
      await tester.tap(find.byKey(const Key('network_retry')));
      await tester.pumpAndSettle();
      expect(client.joined, [('Studio 5G', 'goodpass')]);
      expect(find.byKey(const Key('network_card_error')), findsNothing);
      expect(find.byKey(const Key('network_retry')), findsNothing);
    });

    testWidgets('each failure says what happened, and only a wrong key is '
        'about the password', (tester) async {
      final client = _PageWifiClient();
      await pumpPage(tester, client: client);
      for (final (reason, text) in [
        (
          WifiJoinError.notFound,
          'Couldn’t find Cafe Free. It may be out of range.',
        ),
        (WifiJoinError.noAddress, 'Cafe Free didn’t give Segno an IP address.'),
        (WifiJoinError.noConnection, 'Couldn’t connect to Cafe Free.'),
      ]) {
        client.connectError = WifiHelperException(
          'segno-wifi-ctl: x',
          join: reason,
          restored: 'HomeNet',
        );
        await tester.tap(row('Cafe Free'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('network_connect')));
        await tester.pumpAndSettle();
        expect(find.text(text), findsOneWidget, reason: '$reason');
        expect(find.byKey(const Key('network_retry')), findsOneWidget);
      }
    });
  });

  group('live', () {
    testWidgets('follows a drop and a rejoin NetworkManager made by itself', (
      tester,
    ) async {
      final client = _PageWifiClient();
      await pumpPage(tester, client: client);

      client.connectedSsid = '';
      client.monitor.add(null);
      await tester.pump(WifiCubit.changeSettle);
      await tester.pumpAndSettle();
      expect(find.text('Connection lost'), findsOneWidget);

      client.joiningSsid = 'HomeNet';
      client.monitor.add(null);
      await tester.pump(WifiCubit.changeSettle);
      await tester.pump();
      expect(find.text('Connecting…'), findsOneWidget);
      expect(find.byKey(const Key('network_progress')), findsOneWidget);

      client
        ..joiningSsid = ''
        ..connectedSsid = 'HomeNet';
      client.monitor.add(null);
      await tester.pump(WifiCubit.changeSettle);
      await tester.pumpAndSettle();
      expect(find.text('Connected. Address 10.0.0.4'), findsOneWidget);
    });

    testWidgets('the list rescans on its own every 10 s', (tester) async {
      final client = _PageWifiClient();
      await pumpPage(tester, client: client);
      expect(row('Rehearsal'), findsNothing);

      client.networks = [
        ...client.networks,
        const WifiNetwork(ssid: 'Rehearsal', signal: -50, secured: true),
      ];
      await tester.pump(WifiCubit.scanInterval);
      await tester.pumpAndSettle();
      expect(row('Rehearsal'), findsOneWidget);
      // The Scan button did not flicker for it.
      expect(find.text('Scan'), findsOneWidget);
    });

    testWidgets('no scan runs once the page is closed', (tester) async {
      final client = _PageWifiClient();
      await pumpPage(tester, client: client);
      await tester.pumpWidget(const SizedBox());
      final scans = client.scans;

      await tester.pump(WifiCubit.scanInterval * 3);
      expect(client.scans, scans);
      expect(client.monitor.hasListener, isFalse);
    });
  });

  group('29/05 network details', () {
    testWidgets('Manage shows Connect automatically, Change password, Forget '
        'and Disconnect', (tester) async {
      await pumpPage(tester);

      await tester.tap(action());
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('network_details_dialog')), findsOneWidget);
      expect(find.text('Connect automatically'), findsOneWidget);
      expect(find.text('Change password'), findsOneWidget);
      expect(find.byKey(const Key('network_forget')), findsOneWidget);
      expect(find.byKey(const Key('network_disconnect')), findsOneWidget);
      // Forget network starts at the rows' edge (#1590 NET-1).
      final forget = find.descendant(
        of: find.byKey(const Key('network_forget')),
        matching: find.byType(AppText),
      );
      expect(
        tester.getTopLeft(forget).dx,
        tester.getTopLeft(find.text('Change password')).dx,
      );
    });

    testWidgets('Connect automatically applies in place', (tester) async {
      final client = await pumpPage(tester);

      await tester.tap(action());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('network_auto_connect')));
      await tester.pumpAndSettle();

      expect(client.autoConnectCalls, [('HomeNet', false)]);
      expect(find.byKey(const Key('network_details_dialog')), findsOneWidget);
    });

    testWidgets('Disconnect does not ask', (tester) async {
      final client = await pumpPage(tester);

      await tester.tap(action());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('network_disconnect')));
      await tester.pumpAndSettle();

      expect(client.disconnects, 1);
      expect(find.byKey(const Key('network_forget_dialog')), findsNothing);
      expect(find.text('Choose a network'), findsOneWidget);
    });

    testWidgets('Forget asks to confirm, and Cancel forgets nothing', (
      tester,
    ) async {
      final client = await pumpPage(tester);

      await tester.tap(action());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('network_forget')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('network_forget_dialog')), findsOneWidget);
      expect(find.text('Forget “HomeNet”?'), findsOneWidget);

      await tester.tap(find.byKey(const Key('console_confirm_cancel')));
      await tester.pumpAndSettle();
      expect(client.forgotten, isEmpty);

      await tester.tap(action());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('network_forget')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('console_confirm_confirm')));
      await tester.pumpAndSettle();
      expect(client.forgotten, ['HomeNet']);
    });

    testWidgets('Change password reopens the sheet for that network', (
      tester,
    ) async {
      final client = await pumpPage(tester);

      await tester.tap(action());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('network_change_password')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('network_details_dialog')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const Key('network_password_sheet')),
          matching: find.text('Join HomeNet'),
        ),
        findsOneWidget,
      );

      await type(tester, 'n3wsecret');
      await submitPassword(tester);
      await tester.pumpAndSettle();
      // In range, so the new key is tested by joining with it.
      expect(client.joined, [('HomeNet', 'n3wsecret')]);
    });

    testWidgets('a saved network out of range cannot be joined', (
      tester,
    ) async {
      await pumpPage(tester);

      await tester.tap(row('Old Studio'));
      await tester.pumpAndSettle();
      expect(find.text('Saved network'), findsOneWidget);
      expect(
        tester
            .widget<SystemButton>(find.byKey(const Key('network_connect')))
            .onPressed,
        isNull,
      );
    });
  });

  group('29/06 connection lost', () {
    testWidgets('Reconnect joins the lost network with the key it holds', (
      tester,
    ) async {
      final client = _PageWifiClient(connectedSsid: '');
      await pumpPage(tester, client: client);

      expect(find.text('Connection lost'), findsOneWidget);
      expect(cardText(tester, 'network_card_detail'), 'HomeNet');
      expect(tester.widget<SetupMorphButton>(action()).label, 'Reconnect');
      await tester.tap(action());
      await tester.pumpAndSettle();

      expect(client.joined, [('HomeNet', null)]);
      expect(find.text('Connected. Address 10.0.0.4'), findsOneWidget);
      // The same button turned back into Manage.
      expect(tester.widget<SetupMorphButton>(action()).label, 'Manage');
    });
  });

  group('29/07 Wi-Fi off', () {
    testWidgets('the card and the list say so, and Scan is unavailable', (
      tester,
    ) async {
      final client = await pumpPage(
        tester,
        client: _PageWifiClient(enabled: false),
      );

      expect(find.text('Wi-Fi is off'), findsOneWidget);
      expect(find.text('Turn on to find nearby networks.'), findsOneWidget);
      expect(find.text('No networks while Wi-Fi is off.'), findsOneWidget);
      expect(
        tester
            .widget<SetupMorphButton>(find.byKey(const Key('network_scan')))
            .onTap,
        isNull,
      );

      await tester.tap(find.byKey(const Key('network_wifi_switch')));
      await tester.pumpAndSettle();
      expect(client.enabled, isTrue);
      expect(row('Studio 5G'), findsOneWidget);
    });
  });

  group('29/08 connected without internet', () {
    testWidgets('reads "Connected. No internet"', (tester) async {
      await pumpPage(tester, client: _PageWifiClient()..internet = false);

      expect(
        find.text('Connected. No internet. Address 10.0.0.4'),
        findsOneWidget,
      );
      expect(find.text('Connected. Address 10.0.0.4'), findsNothing);
    });
  });

  group('wired', () {
    Finder block() => find.byKey(const Key('network_wired'));
    Finder says(String text) =>
        find.descendant(of: block(), matching: find.text(text));

    testWidgets('is not there without a cable', (tester) async {
      await pumpPage(tester);
      expect(block(), findsNothing);
    });

    testWidgets('follows a cable going in, its address, and out again', (
      tester,
    ) async {
      final client = await pumpPage(tester);
      Future<void> port(WiredStatus? wired) async {
        client
          ..wired = wired
          ..monitor.add(null);
        await tester.pump(WifiCubit.changeSettle);
        await tester.pumpAndSettle();
      }

      await port(const WiredStatus(connected: false, connecting: true));
      expect(says('Connecting…'), findsOneWidget);
      await port(const WiredStatus(connected: true, ip: '10.0.0.9'));
      expect(says('Connected. Address 10.0.0.9'), findsOneWidget);
      await port(const WiredStatus(connected: false));
      expect(says('Not connected'), findsOneWidget);
      await port(null);
      expect(block(), findsNothing);
      // The Wi-Fi block kept its own connection throughout.
      expect(find.text('Connected. Address 10.0.0.4'), findsOneWidget);
    });

    testWidgets('each connection answers for its own internet', (tester) async {
      await pumpPage(
        tester,
        client: _PageWifiClient()
          ..wired = const WiredStatus(connected: true, ip: '10.0.0.9')
          ..wiredInternet = false,
      );
      expect(says('Connected. No internet. Address 10.0.0.9'), findsOneWidget);
      expect(find.text('Connected. Address 10.0.0.4'), findsOneWidget);
    });

    testWidgets('stays with Wi-Fi off, and has nothing to press', (
      tester,
    ) async {
      await pumpPage(
        tester,
        client: _PageWifiClient(enabled: false)
          ..wired = const WiredStatus(connected: true, ip: '10.0.0.9'),
      );
      expect(find.text('Wi-Fi is off'), findsOneWidget);
      expect(says('Connected. Address 10.0.0.9'), findsOneWidget);
      expect(
        find.descendant(of: block(), matching: find.byType(SetupFocusable)),
        findsNothing,
      );
    });

    testWidgets('shows on a build with no serial', (tester) async {
      await pumpPage(
        tester,
        client: _PageWifiClient()
          ..wired = const WiredStatus(connected: true, ip: '10.0.0.9'),
        facts: const UnsupportedConsoleFactsClient(),
      );
      expect(find.byKey(const Key('network_console')), findsNothing);
      expect(block(), findsOneWidget);
    });
  });

  group('other states', () {
    testWidgets('a scan that finds nothing says so', (tester) async {
      await pumpPage(tester, client: _PageWifiClient()..networks = const []);

      expect(
        find.text('No networks found. Scan to try again.'),
        findsOneWidget,
      );
    });

    testWidgets('only the network the console is on says there are no others', (
      tester,
    ) async {
      final client = _PageWifiClient()
        ..networks = const [
          WifiNetwork(ssid: 'HomeNet', signal: -40, secured: true, saved: true),
        ];
      await pumpPage(tester, client: client);

      expect(find.text('No other networks found.'), findsOneWidget);
    });

    testWidgets('a build without the helper has no switch and no list', (
      tester,
    ) async {
      await pumpPage(tester, client: _PageWifiClient(supported: false));

      expect(find.text('Wi-Fi is not available'), findsOneWidget);
      expect(find.byKey(const Key('network_wifi_switch')), findsNothing);
      expect(find.byKey(const Key('network_scan')), findsNothing);
    });

    testWidgets('until the first read answers it says Checking, and a failed '
        'read is not "no Wi-Fi here"', (tester) async {
      final client = _PageWifiClient()..statusGate = Completer<void>();
      await pumpPage(tester, client: client);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(NetworkSettingsPage)),
      );
      expect(find.text(l10n.setupChecking), findsOneWidget);
      expect(find.text(l10n.wifiUnsupportedBody), findsNothing);

      client.statusGate!.completeError(
        const WifiHelperException('segno-wifi-ctl: unreadable status'),
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.setupChecking), findsNothing);
      expect(find.text(l10n.wifiUnsupportedBody), findsNothing);

      client.statusGate = null;
      await tester.pump(WifiCubit.firstReadRetry);
      await tester.pumpAndSettle();
      expect(cardText(tester, 'network_card_title'), 'HomeNet');
    });

    testWidgets('This console names the console and renames it', (
      tester,
    ) async {
      await pumpPage(tester);

      final name = find.byKey(const Key('network_console_name'));
      expect(
        find.descendant(of: name, matching: find.text('VAMP 16')),
        findsOneWidget,
      );
      await tester.tap(name);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('console_rename_sheet')), findsOneWidget);
      await tester.tap(find.byKey(const Key('console_rename_cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('console_rename_sheet')), findsNothing);
    });

    testWidgets('a build with no serial has no This console block', (
      tester,
    ) async {
      await pumpPage(tester, facts: const UnsupportedConsoleFactsClient());

      expect(find.byKey(const Key('network_console')), findsNothing);
      expect(find.byKey(const Key('network_connection_card')), findsOneWidget);
    });

    testWidgets('leads to Phones and tablets, also without a serial', (
      tester,
    ) async {
      resetSegnoNavigatorForTest();
      final companion = companionRepository(
        server: FakeCompanionServer(),
        settings: SettingsRepository(store: FakeKeyValueStore()),
      );
      addTearDown(() => unawaited(companion.close()));
      await pumpPage(
        tester,
        facts: const UnsupportedConsoleFactsClient(),
        companion: companion,
      );

      expect(find.byKey(const Key('network_console_name')), findsNothing);
      await tester.tap(find.byKey(const Key('network_companion')));
      await tester.pumpAndSettle();
      expect(find.byType(CompanionSettingsPage), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the password sheet keeps one size whatever it shows', (
      tester,
    ) async {
      await pumpPage(tester);
      await tester.tap(row('Studio 5G'));
      await tester.pumpAndSettle();
      final sheet = find.byKey(const Key('network_password_sheet'));
      Size panel() => tester.getSize(
        find.descendant(of: sheet, matching: find.byType(Material)).first,
      );
      final size = panel();

      await type(tester, 'abc');
      await submitPassword(tester);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('network_password_message')), findsOne);
      expect(panel(), size);

      await tester.tap(find.byKey(const Key('keyboard_reveal')));
      await tester.pumpAndSettle();
      expect(panel(), size);
    });

    testWidgets('the Wi-Fi switch holds encoder focus when the page opens', (
      tester,
    ) async {
      await pumpPage(tester);

      final focused = FocusManager.instance.primaryFocus!.context!;
      expect(
        find
            .ancestor(
              of: find.byElementPredicate((e) => e == focused),
              matching: find.byKey(const Key('network_wifi_switch')),
            )
            .evaluate(),
        isNotEmpty,
      );
    });
  });
}
