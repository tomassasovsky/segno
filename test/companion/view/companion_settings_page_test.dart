import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/companion/cubit/companion_cubit.dart';
import 'package:segno/companion/view/companion_settings_page.dart';
import 'package:segno/companion/view/qr_picture.dart';
import 'package:segno/settings/view/setup_kit.dart';

import '../../settings/view/destination_harness.dart';
import '../helpers/fake_companion_server.dart';

void main() {
  group(CompanionSettingsPage, () {
    late FakeCompanionServer server;
    late CompanionRepository repository;

    setUp(() => server = FakeCompanionServer());

    /// Opens the page as Setup › Network does.
    Future<void> open(
      WidgetTester tester, {
      bool enabled = true,
      List<CompanionDevice> devices = const [],
    }) async {
      resetSegnoNavigatorForTest();
      repository = companionRepository(
        server: server,
        settings: await companionSettings(enabled: enabled, devices: devices),
      );
      addTearDown(() => unawaited(repository.close()));
      repository.attach(EmptyCompanionConsole());
      await repository.load();
      await DestinationHarness().pump(tester, companion: repository);
      unawaited(openCompanionSettings());
      await tester.pumpAndSettle();
    }

    /// Ends the page, whose clock runs while it is open.
    Future<void> leave(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }

    Finder inside(String key, String text) =>
        find.descendant(of: find.byKey(Key(key)), matching: find.text(text));

    final code = find.byKey(const Key('companion_code'));

    testWidgets('is off at first, and opens a port when it is turned on', (
      tester,
    ) async {
      await open(tester, enabled: false);
      expect(server.binds, 0);
      expect(code, findsNothing);

      await tester.tap(find.byKey(const Key('companion_switch')));
      await tester.pumpAndSettle();

      expect(server.openPort, kCompanionPort);
      expect(inside('companion_address', '192.168.1.20'), findsOneWidget);
      expect(inside('companion_name', 'Segno'), findsOneWidget);
      expect(
        tester.widget<Text>(code).data?.replaceAll(' ', ''),
        repository.state.code,
      );

      await tester.tap(find.byKey(const Key('companion_switch')));
      await tester.pumpAndSettle();
      expect(server.openPort, isNull);
      expect(code, findsNothing);
      await leave(tester);
    });

    testWidgets('says that the port is taken, and tries again', (tester) async {
      server.isPortTaken = true;
      await open(tester);
      expect(find.byKey(const Key('companion_failed')), findsOneWidget);
      expect(code, findsNothing);

      server.isPortTaken = false;
      await tester.tap(find.byKey(const Key('companion_retry')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('companion_failed')), findsNothing);
      expect(code, findsOneWidget);
      await leave(tester);
    });

    testWidgets('shows the link to scan, and a new one with each code', (
      tester,
    ) async {
      await open(tester);
      final picture = find.byType(QrPicture);
      final link = repository.state.pairingLink!;
      expect(PairingLink.tryParse(link)?.code, repository.state.code);
      expect(tester.widget<QrPicture>(picture).text, link);
      expect(
        find.bySemanticsLabel('QR code to scan with the Segno app'),
        findsOneWidget,
      );

      repository
        ..closePairing()
        ..openPairing();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();

      final next = repository.state.pairingLink!;
      expect(next, isNot(link));
      expect(tester.widget<QrPicture>(picture).text, next);
      await leave(tester);
    });

    testWidgets('says how long the code still holds', (tester) async {
      await open(tester);

      final time = find.byKey(const Key('companion_code_time'));
      final words = tester.widget<Text>(time).data!;
      final shown = RegExp(r'^New code in (\d):(\d\d)$').firstMatch(words)!;
      final left = tester.element(time).read<CompanionCubit>().state;
      expect(
        Duration(
          minutes: int.parse(shown.group(1)!),
          seconds: int.parse(shown.group(2)!),
        ),
        left.codeTimeLeft,
      );
      await leave(tester);
    });

    testWidgets('has nothing to scan on no network, and says why', (
      tester,
    ) async {
      server.addresses = [];
      await open(tester);

      expect(inside('companion_address', 'Not on a network'), findsOneWidget);
      expect(
        inside('companion_code_block', 'Not on a network'),
        findsOneWidget,
      );
      expect(find.byType(QrPicture), findsNothing);
      expect(code, findsOneWidget);

      server.addresses = ['192.168.1.20'];
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.byType(QrPicture), findsOneWidget);
      await leave(tester);
    });

    testWidgets('says which device connected and marks it', (tester) async {
      await open(
        tester,
        devices: [
          pairedDevice('a', name: 'Tablet'),
          pairedDevice('b', name: 'Phone'),
        ],
      );
      expect(find.byType(SetupStatus), findsNothing);

      server.connect('a');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();

      expect(find.text('Tablet connected'), findsOneWidget);
      expect(inside('companion_device_a', 'Connected'), findsOneWidget);
      expect(inside('companion_device_b', 'Connected'), findsNothing);
      await leave(tester);
      await repository.close();
    });

    testWidgets('forgets a device only after it asked', (tester) async {
      await open(tester, devices: [pairedDevice('a', name: 'Tablet')]);

      await tester.tap(find.byKey(const Key('companion_forget_a')));
      await tester.pumpAndSettle();
      expect(find.text('Forget “Tablet”?'), findsOneWidget);
      expect(repository.state.devices, hasLength(1));

      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('companion_forget_sheet')),
          matching: find.text('Forget'),
        ),
      );
      await tester.pumpAndSettle();

      expect(repository.state.devices, isEmpty);
      expect(find.byKey(const Key('companion_no_devices')), findsOneWidget);
      await leave(tester);
    });

    testWidgets('ends the code as soon as the player leaves', (tester) async {
      await open(tester);
      expect(repository.state.code, isNotNull);

      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pump();

      expect(repository.state.code, isNull);
      await tester.pumpAndSettle();
    });

    testWidgets('a visit during the way out keeps its own code', (
      tester,
    ) async {
      await open(tester);
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pump();
      unawaited(openCompanionSettings());
      await tester.pumpAndSettle();

      expect(repository.state.code, isNotNull);
      expect(code, findsOneWidget);
      await leave(tester);
    });

    testWidgets('reads the code digit by digit', (tester) async {
      await open(tester);

      expect(
        tester.widget<Text>(code).semanticsLabel,
        repository.state.code!.split('').join(' '),
      );
      await leave(tester);
    });
  });
}
