import 'package:spawn_process/spawn_process.dart';
import 'package:test/test.dart';
import 'package:wifi_client/wifi_client.dart';

Future<RunningHelper> _unusedStart(String executable, List<String> arguments) =>
    throw UnimplementedError();

void main() {
  group('FakeWifiClient', () {
    test('starts associated to a saved network in range', () async {
      final client = FakeWifiClient();
      final status = await client.status();

      expect(status.supported, isTrue);
      expect(status.enabled, isTrue);
      expect(status.connected, isTrue);
      expect(status.ssid, isNotEmpty);
      expect(status.ip, isNotEmpty);
    });

    test('an unreadable status throws, as the helper client does', () {
      final client = FakeWifiClient()..statusUnreadable = true;
      expect(client.status(), throwsA(isA<WifiHelperException>()));
    });

    test('offers the four row states the mockups draw', () async {
      final networks = await FakeWifiClient().scan();

      expect(networks.where((n) => n.saved && n.inRange), isNotEmpty);
      expect(networks.where((n) => n.saved && !n.inRange), isNotEmpty);
      expect(networks.where((n) => n.secured && !n.saved), isNotEmpty);
      expect(networks.where((n) => !n.secured), isNotEmpty);
    });

    test('a wrong passphrase fails the way the supplicant does', () async {
      final client = FakeWifiClient();

      // Failure is reachable on purpose: a fake that always succeeds cannot
      // drive the failure banner the mockups specify.
      await expectLater(
        client.connect('Studio 5G', psk: 'nope'),
        throwsA(
          isA<WifiHelperException>()
              .having((e) => e.restored, 'restored', 'MyHouseWTF_es')
              .having((e) => e.join, 'join', WifiJoinError.wrongPassword),
        ),
      );
      await client.connect('Studio 5G', psk: FakeWifiClient.workingPassphrase);
      expect((await client.status()).ssid, 'Studio 5G');
    });

    test(
      'an out-of-range saved network refuses rather than pretending',
      () async {
        final client = FakeWifiClient();
        final absent = (await client.scan()).firstWhere((n) => !n.inRange);

        await expectLater(
          client.connect(absent.ssid),
          throwsA(
            isA<WifiHelperException>().having(
              (e) => e.join,
              'join',
              WifiJoinError.notFound,
            ),
          ),
        );
      },
    );

    test('announces each change it makes', () async {
      final client = FakeWifiClient();
      var changes = 0;
      final subscription = client.changes().listen((_) => changes++);
      addTearDown(subscription.cancel);

      await client.disconnect();
      await client.connect('Cafe Free');
      await client.setEnabled(enabled: false);
      await Future<void>.delayed(Duration.zero);
      expect(changes, 3);
    });

    test('forget drops the credential and the association', () async {
      final client = FakeWifiClient();
      final ssid = (await client.status()).ssid;

      await client.forget(ssid);

      expect((await client.status()).connected, isFalse);
      final network = (await client.scan()).where((n) => n.ssid == ssid);
      expect(network.isEmpty || !network.first.saved, isTrue);
    });

    test('powering off empties the scan and drops the association', () async {
      final client = FakeWifiClient();

      await client.setEnabled(enabled: false);

      expect((await client.status()).enabled, isFalse);
      expect((await client.status()).connected, isFalse);
      expect(await client.scan(), isEmpty);
    });

    test('reports saved networks with Connect automatically', () async {
      final client = FakeWifiClient();
      final status = await client.status();

      expect(status.autoConnect[status.ssid], isTrue);
      expect(status.lastSsid, status.ssid);

      await client.setAutoConnect(status.ssid, enabled: false);
      expect((await client.status()).autoConnect[status.ssid], isFalse);
    });

    test('a dropped link leaves the last network to reconnect to', () async {
      final client = FakeWifiClient();
      final ssid = (await client.status()).ssid;

      await client.disconnect();
      final status = await client.status();
      expect(status.connected, isFalse);
      expect(status.lastSsid, ssid);
    });

    test('the connectivity answer is settable for desktop runs', () async {
      final client = FakeWifiClient();
      expect(await client.checkConnectivity(), isTrue);
      client.internet = false;
      expect(await client.checkConnectivity(), isFalse);
      expect(await client.checkWiredConnectivity(), isFalse);
    });

    test('has a cable in, which a desktop run can pull', () async {
      final client = FakeWifiClient();
      expect((await client.status()).wired?.connected, isTrue);
      client.wired = null;
      expect((await client.status()).wired, isNull);
    });

    test('remembers whether reconnects are held', () async {
      final client = FakeWifiClient();
      expect(client.reconnectsHeld, isFalse);
      await client.holdReconnects(hold: true);
      expect(client.reconnectsHeld, isTrue);
      await client.holdReconnects(hold: false);
      expect(client.reconnectsHeld, isFalse);
    });

    test('changing the key of a network never saved is refused', () async {
      await expectLater(
        FakeWifiClient().changePassword('Cafe Free', 'whatever1'),
        throwsA(
          isA<WifiHelperException>().having(
            (e) => e.message,
            'message',
            'segno-wifi-ctl: no saved network named Cafe Free',
          ),
        ),
      );
    });

    test('changing the key of a saved network is accepted', () async {
      final client = FakeWifiClient();
      final ssid = (await client.status()).ssid;

      await expectLater(client.changePassword(ssid, 'whatever1'), completes);
    });

    test('auto-connect for a network never saved is refused', () async {
      await expectLater(
        FakeWifiClient().setAutoConnect('Cafe Free', enabled: false),
        throwsA(
          isA<WifiHelperException>().having(
            (e) => e.message,
            'message',
            'segno-wifi-ctl: no saved network named Cafe Free',
          ),
        ),
      );
    });

    test('auto-connect for a saved network is accepted', () async {
      final client = FakeWifiClient();
      final ssid = (await client.status()).ssid;

      await expectLater(client.setAutoConnect(ssid, enabled: false), completes);
    });

    test('delays are real, so a spinner has time to be seen', () async {
      final client = FakeWifiClient();
      final watch = Stopwatch()..start();
      await client.scan();
      watch.stop();

      // A scan that resolves between frames never shows its spinner, which
      // makes the in-flight states unreachable — the point of the fake.
      expect(watch.elapsedMilliseconds, greaterThan(100));
    });
  });

  group('createWifiClient', () {
    test('is off by default, so a shipped build invents no networks', () {
      // Asserted from both sides so the flag is covered by the ordinary CI
      // run, which does not set it.
      expect(kFakeRadios, isFalse);
      expect(
        createWifiClient(run: runProcess, start: _unusedStart),
        isNot(isA<FakeWifiClient>()),
      );
    });
  });
}
