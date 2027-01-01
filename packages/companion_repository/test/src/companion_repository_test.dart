import 'dart:async';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:companion_server_client/companion_server_client.dart';
import 'package:test/test.dart';

import '../helpers/rig.dart';

void main() {
  group('$CompanionRepository server', () {
    late ConsoleCertificate certificate;

    setUp(() => certificate = ConsoleCertificate.generate());

    test('opens no port until the player turns it on', () {
      inFakeTime((rig) {
        unawaited(rig.repository.load());
        rig.repository.attach(rig.console);
        rig.settle();
        expect(rig.server.port, isNull);
        expect(rig.state, const CompanionState());

        unawaited(rig.repository.setEnabled(enabled: true));
        rig.settle();
        expect(rig.server.port, kCompanionPort);
        expect(rig.state.status, CompanionStatus.on);
        expect(rig.state.addresses, ['192.168.1.20']);
        expect(rig.store.saved.enabled, isTrue);
      });
    });

    test(
      'starts by itself once both the settings and the console are there',
      () {
        for (final consoleFirst in [true, false]) {
          inFakeTime((rig) {
            rig.store.saved = CompanionSettings(
              enabled: true,
              certificate: certificate,
            );
            void attach() => rig.repository.attach(rig.console);
            if (consoleFirst) attach();
            unawaited(rig.repository.load());
            rig.settle();
            if (!consoleFirst) {
              expect(rig.state.status, CompanionStatus.starting);
              expect(rig.server.port, isNull);
              attach();
              rig.settle();
            }
            expect(rig.state.status, CompanionStatus.on);
            expect(rig.server.certificate, certificate.pem);
          });
        }
      },
    );

    test('makes its certificate once and shows it from then on', () {
      late CompanionSettings saved;
      inFakeTime((rig) {
        rig.start();
        saved = rig.store.saved;
        expect(rig.server.certificate, saved.certificate!.pem);
        expect(rig.server.privateKey, saved.certificate!.privateKeyPem);
        expect(rig.requests.hello().consoleName, 'Segno');
      });
      inFakeTime((rig) {
        rig.store.saved = saved;
        rig.start();
        expect(rig.server.certificate, saved.certificate!.pem);
      });
    });

    test('makes no certificate while it was never turned on', () {
      inFakeTime((rig) {
        unawaited(rig.repository.load());
        rig.repository.attach(rig.console);
        unawaited(rig.repository.setEnabled(enabled: false));
        rig.settle();
        expect(rig.store.saved.certificate, isNull);
      });
    });

    test('has its certificate saved before a device can reach it', () {
      inFakeTime((rig) {
        final gate = rig.store.gate = Completer();
        unawaited(rig.repository.load());
        rig.repository.attach(rig.console);
        rig.settle();
        unawaited(rig.repository.setEnabled(enabled: true));
        rig.settle();
        expect(rig.server.port, isNull);

        gate.complete();
        rig.settle();
        expect(rig.store.saved.certificate, isNotNull);
        expect(rig.state.status, CompanionStatus.on);
      });
    });

    test('goes by its new name', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.consoleName = 'Stage left';

        expect(rig.requests.hello().consoleName, 'Stage left');
        final link = rig.online();
        expect((link.got.first as Welcome).consoleName, 'Stage left');
      });
    });

    test('shows a port that is taken, and tries again when asked', () {
      inFakeTime((rig) {
        rig.server.refusal = const CompanionBindException('in use');
        unawaited(rig.repository.load());
        rig.repository.attach(rig.console);
        unawaited(rig.repository.setEnabled(enabled: true));
        rig.settle();
        expect(rig.state.status, CompanionStatus.failed);
        expect(rig.log.single, contains('in use'));

        unawaited(rig.repository.setEnabled(enabled: false));
        rig.settle();
        expect(rig.state.status, CompanionStatus.off);

        rig.server.refusal = null;
        unawaited(rig.repository.setEnabled(enabled: true));
        rig.settle();
        expect(rig.state.status, CompanionStatus.on);
      });
    });

    test('ends off when it is turned off while it starts', () {
      inFakeTime((rig) {
        final gate = rig.server.gate = Completer();
        final statuses = <CompanionStatus>[];
        rig.repository.states.listen((state) => statuses.add(state.status));
        unawaited(rig.repository.load());
        rig.repository.attach(rig.console);
        unawaited(rig.repository.setEnabled(enabled: true));
        rig.settle();
        unawaited(rig.repository.setEnabled(enabled: false));
        rig.settle();
        gate.complete();
        rig.settle();
        expect(rig.server.requests, isNull);
        expect(statuses, [CompanionStatus.starting, CompanionStatus.off]);
      });
    });

    test('says why to each device when it is turned off, and is gone', () {
      inFakeTime((rig) {
        rig.start();
        final link = rig.online();
        unawaited(rig.repository.setEnabled(enabled: false));
        rig.wait(100);
        expect(link.got.last, const ServerBye(ByeReason.turnedOff));
        expect(link.isClosed, isTrue);
        expect(rig.server.requests, isNull);
        expect(rig.state.status, CompanionStatus.off);
        expect(rig.state.connected, isEmpty);
      });
    });

    test('runs nothing more once the console closes', () {
      inFakeTime((rig) {
        rig.start();
        final link = rig.online();
        final id = link.deviceId;
        final requests = rig.requests;
        var closed = false;
        unawaited(rig.repository.close().then((_) => closed = true));
        link.say(_do(rig, const Play()));
        // Until the port is free, somebody may still knock.
        expect(requests.mayConnect(id), isFalse);
        final late = FakeConnection(id);
        requests.connected(late);
        rig.wait(100);
        expect(rig.console.ran, isEmpty);
        expect(link.got.last, const ServerBye(ByeReason.shuttingDown));
        expect(late.got, [const ServerBye(ByeReason.shuttingDown)]);
        expect(closed, isTrue);
      });
    });

    test('closes in a second though a device takes nothing', () {
      inFakeTime((rig) {
        rig.start();
        final link = rig.online()..stall();
        rig.console.change({StateKeys.click: click(0.5)});
        rig.wait(100);
        var closed = false;
        unawaited(rig.repository.close().then((_) => closed = true));
        rig.wait(1100);
        expect(link.isClosed, isTrue);
        expect(closed, isTrue);
      });
    });

    test('goes on when the server does not close well', () {
      inFakeTime((rig) {
        rig.start();
        rig.server.closeFailure = Exception('busy');
        unawaited(rig.repository.setEnabled(enabled: false));
        rig.settle();
        expect(rig.state.status, CompanionStatus.off);
        expect(rig.log.single, contains('busy'));
      });
    });

    test('lets no device in until its settings can be read', () {
      final phone = CompanionDevice(
        id: 'p',
        installId: 'phone',
        name: 'Phone',
        pairedAt: DateTime(2026),
        tokenHash: 'hash',
      );
      final saved = CompanionSettings(
        certificate: certificate,
        devices: [phone],
      );
      inFakeTime((rig) {
        rig.store
          ..saved = saved
          ..failure = Exception('disk');
        unawaited(rig.repository.load());
        rig.repository.attach(rig.console);
        unawaited(rig.repository.setEnabled(enabled: true));
        rig.settle();
        // A phone would pair with a console that has another id later.
        expect(rig.server.requests, isNull);
        expect(rig.state.status, CompanionStatus.failed);
        expect(rig.log, everyElement(contains('disk')));

        rig.store.failure = null;
        expect(rig.store.saved, saved);
        unawaited(rig.repository.setEnabled(enabled: true));
        rig.settle();
        expect(rig.state.status, CompanionStatus.on);
        expect(rig.server.certificate, certificate.pem);
        final tablet = rig.paired();
        expect(rig.store.saved.certificate, certificate);
        expect(
          [for (final device in rig.store.saved.devices) device.id],
          ['p', tablet],
        );
      });
    });

    test('stays off when turned off before they could be read', () {
      inFakeTime((rig) {
        rig.store
          ..saved = CompanionSettings(enabled: true, certificate: certificate)
          ..failure = Exception('disk');
        unawaited(rig.repository.load());
        rig.repository.attach(rig.console);
        rig
          ..settle()
          ..store.failure = null;
        unawaited(rig.repository.setEnabled(enabled: false));
        rig.settle();
        expect(rig.state.status, CompanionStatus.off);
        expect(rig.store.saved, CompanionSettings(certificate: certificate));
      });
    });

    test('starts afresh over settings that nothing can read', () {
      inFakeTime((rig) {
        rig.store.failure = const CompanionFormatException('settings');
        unawaited(rig.repository.load());
        rig.settle();
        rig.store.failure = null;
        rig.start();
        expect(rig.store.saved.enabled, isTrue);
      });
    });

    test('hands the takes on', () {
      inFakeTime((rig) {
        rig.start();
        final found = <Object?>[];
        unawaited(rig.requests.files('take-1').then(found.add));
        unawaited(rig.requests.files('take-2').then(found.add));
        unawaited(rig.requests.peaks('take-1').then(found.add));
        unawaited(rig.requests.downloadsPaused.first.then(found.add));
        rig.settle();
        expect(
          found,
          unorderedEquals([
            const ServedTake(files: [], sampleRate: 48000),
            null,
            const PeaksRefused(RouteReason.playing),
            true,
          ]),
        );
      });
    });

    test('passes on what is asked about the pedals of a take', () {
      inFakeTime((rig) {
        rig.start();
        final CompanionRequests(
          :takePedals,
          :setTakePedals,
          :remade,
          :remadePiece,
        ) = rig.requests;
        const ask = PedalsAsk({'loop:0:0': []});
        final found = <Object?>[];
        for (final answer in <Future<Object?>>[
          takePedals('take-1', language: 'es'),
          takePedals('take-2', language: 'es'),
          setTakePedals('take-1', 'track:0', ask, language: 'es'),
          remade('take-1', 'track:0', '5d41402a', deviceId: 'tablet'),
          remadePiece('take-1', 'track:0', '5d41402a', 3, deviceId: 'tablet'),
        ]) {
          unawaited(answer.then(found.add));
          rig.settle();
        }

        expect(found, [
          pedals('es'),
          null,
          boardOf('track:0 es loop:0:0'),
          const RemadeReply(RemadeState.waiting),
          const RemadePiece(path: '/cache/a.wav', start: 44, bytes: 3),
        ]);
      });
    });

    test('needs neither a clock nor a log', () async {
      final repository = CompanionRepository(
        server: FakeServerClient(),
        store: FakeDeviceStore()..failure = Exception('disk'),
        consoleName: 'Segno',
      )..openPairing();
      expect(repository.state.code, matches(RegExp(r'^\d{6}$')));
      expect(repository.state.codeEndsAt, isPositive);
      await repository.load();
      await repository.close();
      expect(repository.state, const CompanionState());
    });
  });

  group('$CompanionRepository pairing', () {
    const wrongCode = PairRefused(.wrongCode);

    test('pairs nobody while the page is closed', () {
      inFakeTime((rig) {
        rig.start();
        expect(rig.requests.hello().pairing, isFalse);
        expect(
          rig.pair(code: ''),
          const PairRefused(RouteReason.pairingClosed),
        );

        rig.repository.openPairing();
        final code = rig.state.code!;
        expect(rig.requests.hello().pairing, isTrue);
        rig.repository.closePairing();
        expect(rig.state.code, isNull);
        expect(rig.state.codeEndsAt, isNull);
        expect(
          rig.pair(code: code),
          const PairRefused(RouteReason.pairingClosed),
        );
      });
    });

    test('pairs a tablet and a phone in one visit to the page', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        final first = rig.state.code;
        final tablet = rig.pair() as PairAccepted;
        expect(rig.state.code, isNot(first));
        rig.wait(1000);
        final phone = rig.pair(installId: 'phone') as PairAccepted;

        expect(rig.deviceOf(tablet.token), tablet.deviceId);
        expect(rig.deviceOf(phone.token), phone.deviceId);
        expect(rig.deviceOf('${phone.token}x'), isNull);
        expect(rig.state.devices.map((device) => device.name), [
          "Ana's tablet",
          "Ana's phone",
        ]);
        expect(rig.store.saved.devices, rig.state.devices);
        expect(
          '${rig.store.saved.toJson()}',
          isNot(anyOf(contains(tablet.token), contains(phone.token))),
        );
      });
    });

    test('pairs again when the reply was lost, with one record', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        final app = rig.begin() as PairingApp;
        final lost = rig.finish(app) as PairAccepted;
        rig.wait(1000);
        final shown = rig.state.code;

        // The same, whichever of the two the device kept.
        expect(rig.finish(app), lost);
        expect(rig.deviceOf(lost.token), lost.deviceId);
        expect(rig.state.devices, hasLength(1));
        expect(rig.state.code, shown, reason: 'nobody used the new code');
      });
    });

    test('pairs one device with an exchange, for 30 s from its start', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        final app = rig.begin() as PairingApp;
        expect(rig.finish(app), isA<PairAccepted>());
        expect(rig.finish(app, installId: 'phone'), wrongCode);
        rig.wait(29999);
        expect(rig.finish(app), isA<PairAccepted>());
        rig.wait(1);
        expect(rig.finish(app), wrongCode);
      });
    });

    test('pairs a device anew with one record and another token', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        final before = rig.pair() as PairAccepted;
        rig.wait(1000);
        final after = rig.pair() as PairAccepted;

        expect(after.deviceId, before.deviceId);
        expect(rig.deviceOf(before.token), isNull);
        expect(rig.deviceOf(after.token), after.deviceId);
        expect(rig.state.devices, hasLength(1));
      });
    });

    test('takes a used code from nobody', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        final code = rig.state.code!;
        rig
          ..pair()
          ..wait(1000);
        expect(rig.pair(code: code), wrongCode);
      });
    });

    test('ends the exchange of a wrong proof', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        final app = rig.begin() as PairingApp;
        expect(rig.finish(app, proof: Uint8List(32)), wrongCode);
        expect(rig.finish(app), wrongCode);
        expect(rig.state.devices, isEmpty);
      });
    });

    test('pairs nobody through a machine in between, which shows a '
        'certificate of its own', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        final app = rig.begin(
          certificateDer: ConsoleCertificate.generate().der,
        ) as PairingApp;
        expect(rig.finish(app), wrongCode);
        expect(rig.state.devices, isEmpty);
      });
    });

    test('pairs the first of two devices that have the same code', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        final tablet = rig.begin() as PairingApp;
        final phone = rig.begin(address: '10.0.0.3') as PairingApp;
        expect(rig.finish(phone, installId: 'phone'), isA<PairAccepted>());
        expect(rig.finish(tablet), wrongCode);
        // The other can still ask again.
        expect(rig.finish(phone, installId: 'phone'), isA<PairAccepted>());
      });
    });

    test('pairs a device whose code runs out meanwhile', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        rig.wait(119000);
        final code = rig.state.code;
        final app = rig.begin() as PairingApp;
        rig.wait(2000);
        expect(rig.state.code, isNot(code));
        expect(rig.finish(app), isA<PairAccepted>());
      });
    });

    test('ends the exchanges when the page closes', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        final app = rig.begin() as PairingApp;
        rig.repository.closePairing();
        expect(rig.finish(app), const PairRefused(.pairingClosed));
        rig.repository.openPairing();
        expect(rig.finish(app), wrongCode);
      });
    });

    test('ends the exchanges when it is turned off', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        final app = rig.begin() as PairingApp;
        for (final enabled in [false, true]) {
          unawaited(rig.repository.setEnabled(enabled: enabled));
          rig.settle();
        }
        expect(rig.finish(app), wrongCode);
      });
    });

    test('begins none while it is being turned off', () {
      inFakeTime((rig) {
        rig.start();
        final link = rig.online()..stall();
        rig.console.change({StateKeys.click: click(0.5)});
        rig
          ..wait(1000)
          ..repository.openPairing();
        unawaited(rig.repository.setEnabled(enabled: false));
        rig.settle();

        // That device does not go, and the port is still there.
        expect(link.isClosed, isFalse);
        expect(rig.pair(), const PairRefused(.pairingClosed));
      });
    });

    test('refuses what is no message of an exchange', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        expect(
          rig.requests.startPairing(
            PairStartAsk(Uint8List(3)),
            address: '10.0.0.2',
          ),
          const PairRefused(.badMessage),
        );
      });
    });

    test('keeps its code while another device sends wrong ones', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        final code = rig.state.code!;
        for (var tries = 1; tries <= 20; tries++) {
          expect(
            rig.pair(installId: 'other', code: 'x', address: '10.0.0.9'),
            const PairRefused(RouteReason.wrongCode),
          );
          rig.wait(1000);
        }
        rig.pair(installId: 'other', code: 'x', address: '10.0.0.9');

        expect(rig.state.code, code);
        expect(rig.pair(), isA<PairAccepted>());
      });
    });

    test('takes one try a second from an address', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        rig
          ..pair(code: 'x')
          ..wait(900);
        expect(rig.pair(), const PairRefused(RouteReason.slowDown));
        // The try that was refused does not make the player wait longer.
        rig.wait(100);
        expect(rig.pair(), isA<PairAccepted>());
      });
    });

    test('takes five tries a second from all addresses together', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        WireValue guess(int host) =>
            rig.pair(installId: '$host', code: 'x', address: '10.0.1.$host');
        for (var second = 0; second < 3; second++) {
          expect(
            [for (var host = 0; host < 50; host++) guess(host)],
            [
              ...List.filled(5, const PairRefused(RouteReason.wrongCode)),
              ...List.filled(45, const PairRefused(RouteReason.slowDown)),
            ],
          );
          expect(rig.pair(), const PairRefused(RouteReason.slowDown));
          rig.wait(1000);
        }
        expect(rig.pair(), isA<PairAccepted>());
      });
    });

    test('shows a new code every two minutes, and when each ends', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        final code = rig.state.code!;
        final endsAt = rig.now + const Duration(minutes: 2).inMicroseconds;
        expect(rig.state.codeEndsAt, endsAt);
        rig.repository.openPairing();
        rig.wait(119999);
        expect(rig.state.code, code, reason: 'opening twice changes nothing');
        rig.wait(1);
        expect(rig.state.code, isNot(code));
        expect(rig.state.codeEndsAt, greaterThan(endsAt));
      });
    });

    test('gives the link to scan with each code, while there is a way to the '
        'console', () {
      inFakeTime((rig) {
        rig.start();
        expect(rig.state.pairingLink, isNull);

        rig.server.addresses = ['192.168.1.20', '10.0.0.4'];
        rig.repository.openPairing();
        final link = PairingLink.tryParse(rig.state.pairingLink!)!;
        expect(
          link,
          PairingLink(
            consoleId: consoleIdOf(rig.store.saved.certificate!.der),
            code: rig.state.code!,
            addresses: const [
              (host: '192.168.1.20', port: kCompanionPort),
              (host: '10.0.0.4', port: kCompanionPort),
            ],
          ),
        );

        rig.wait(120000);
        final next = PairingLink.tryParse(rig.state.pairingLink!)!;
        expect(next.code, rig.state.code);
        expect(next.code, isNot(link.code));

        rig.server.addresses = [];
        rig.repository.openPairing();
        expect(rig.state.code, isNotNull);
        expect(rig.state.pairingLink, isNull);

        rig.server.addresses = ['10.0.0.4'];
        rig.repository
          ..openPairing()
          ..closePairing();
        expect(rig.state.pairingLink, isNull);
      });
    });

    test('shows where the console is when the page opens', () {
      inFakeTime((rig) {
        rig.start();
        rig.server.addresses = ['10.0.0.4'];
        rig.repository.openPairing();
        expect(rig.state.addresses, ['10.0.0.4']);
      });
    });

    test('forgets a device and ends its link', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        final tablet = rig.pair() as PairAccepted;
        rig.wait(1000);
        final phone = rig.pair(installId: 'phone') as PairAccepted;
        final link = rig.online(deviceId: tablet.deviceId);
        final other = rig.online(deviceId: phone.deviceId);
        unawaited(rig.repository.forget(tablet.deviceId));
        rig.wait(100);

        expect(link.got.last, const ServerBye(ByeReason.forgotten));
        expect(link.isClosed, isTrue);
        expect(other.isClosed, isFalse);
        expect(rig.deviceOf(tablet.token), isNull);
        expect(rig.store.saved.devices.single.id, phone.deviceId);
        expect(rig.state.connected, {phone.deviceId});
        // Its token was checked just before.
        final late = rig.connect(tablet.deviceId);
        expect(late.got, [const ServerBye(ByeReason.forgotten)]);
      });
    });

    test('ends the download of a device it forgets', () {
      inFakeTime((rig) {
        rig.start();
        final tablet = rig.paired();
        unawaited(rig.repository.forget(tablet));
        rig.settle();
        expect(rig.server.endedDownloads, [tablet]);
      });
    });

    test('ends the exchange of a device that it forgot', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        final app = rig.begin() as PairingApp;
        final tablet = rig.finish(app) as PairAccepted;
        unawaited(rig.repository.forget(tablet.deviceId));
        rig.settle();
        expect(rig.finish(app), wrongCode);
      });
    });

    test('puts neither a code nor a token in the log', () {
      inFakeTime((rig) {
        rig.start();
        rig.repository.openPairing();
        rig.store.failure = Exception('disk');
        final code = rig.state.code!;
        final reply = rig.pair() as PairAccepted;
        expect(rig.log, isNotEmpty);
        expect(
          rig.log.join(),
          isNot(anyOf(contains(code), contains(reply.token))),
        );
      });
    });
  });
}

Do _do(Rig rig, Command command) =>
    Do(id: 1, revision: 1, at: rig.now, command: command);
