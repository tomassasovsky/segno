import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:companion_server_client/companion_server_client.dart';
import 'package:pairing_crypto/pairing_crypto.dart';
import 'package:test/test.dart';

import '../helpers/rig.dart';

/// The repository on the server that the console runs. Every other test has a
/// scripted one.
void main() {
  group('$CompanionRepository over $HttpCompanionServerClient', () {
    late ScriptedConsole console;
    late _FreePort client;
    late List<String> log;
    late CompanionRepository repository;
    late HttpClient http;
    late FakeDeviceStore store;

    setUp(() async {
      console = ScriptedConsole();
      store = FakeDeviceStore();
      client = _FreePort();
      log = [];
      http = HttpClient()
        // It encrypts every connection, and takes any certificate.
        ..connectionFactory = (uri, _, _) => SecureSocket.startConnect(
          uri.host,
          uri.port,
          onBadCertificate: (_) => true,
        );
      repository = CompanionRepository(
        server: client,
        store: store,
        consoleName: 'Segno',
        log: log.add,
      )..attach(console);
      await repository.setEnabled(enabled: true);
      expect(repository.state.status, CompanionStatus.on);
    });

    tearDown(() async {
      http.close(force: true);
      await repository.close();
      expect(log, isEmpty);
    });

    Uri uri(String path) => Uri.parse('http://127.0.0.1:${client.port}$path');

    Future<Map<String, Object?>> post(String path, WireValue ask) async {
      final request = await http.postUrl(uri(path));
      request.write(CompanionCodec.encode(ask));
      final response = await request.close();
      final body = await utf8.decodeStream(response);
      expect(response.statusCode, HttpStatus.ok);
      return CompanionCodec.decodeBody(body);
    }

    Future<PairAccepted> pair() async {
      repository.openPairing();
      final exchange = PairingExchange(
        .app,
        code: repository.state.code!,
        certificateDer: store.saved.certificate!.der,
      );
      final started = PairStarted.fromJson(
        await post('/pair/start', PairStartAsk(exchange.message)),
      );
      final proofs = exchange.finish(started.message);
      final finished = PairFinished.fromJson(
        await post(
          '/pair/finish',
          PairFinishAsk(
            exchangeId: started.exchangeId,
            proof: proofs.mine,
            deviceName: "Ana's tablet",
            installId: 'tablet',
          ),
        ),
      );
      expect(proofs.isTheirs(finished.proof), isTrue);
      return finished.accepted;
    }

    Future<_Link> open(String token) async => _Link(
      await WebSocket.connect(
        'ws://127.0.0.1:${client.port}/ws',
        headers: {HttpHeaders.authorizationHeader: 'Bearer $token'},
        customClient: http,
      ),
    )..say(const ClientHello(app: '1.0.0', language: 'en'));

    test('pairs a device, shows it the state, answers its command after what '
        'it did, and says goodbye when it is turned off', () async {
      final paired = await pair();
      final link = await open(paired.token);

      expect(await link.next<Welcome>(), isA<Welcome>());
      final snapshot = await link.next<Snapshot>();
      expect(snapshot.state, console.state);
      expect(repository.state.connected, {paired.deviceId});

      console.onRun = (_) async {
        console.state[StateKeys.click] = click(.5);
        return const .ok();
      };
      link
        ..say(const ClockAsk(1))
        ..say(
          Do(
            id: 1,
            revision: snapshot.revision,
            at: Timeline.now,
            command: const SetClickLevel(.5),
          ),
        );
      expect((await link.next<ClockReply>()).t1, 1);
      final patch = await link.next<Patch>();
      expect(patch.state, {StateKeys.click: click(.5)});
      expect((await link.next<Result>()).answer, const CommandAnswer.ok());

      unawaited(repository.setEnabled(enabled: false));
      expect((await link.next<ServerBye>()).reason, ByeReason.turnedOff);
    });

    test('lets in no device that it forgot', () async {
      final paired = await pair();
      final link = await open(paired.token);
      await link.next<Snapshot>();

      unawaited(repository.forget(paired.deviceId));
      expect((await link.next<ServerBye>()).reason, ByeReason.forgotten);
      await expectLater(open(paired.token), throwsA(isA<WebSocketException>()));
    });
  });
}

/// The console's server on a port of its own, so that suites run side by side.
class _FreePort implements CompanionServerClient {
  int? port;

  @override
  Future<CompanionServer> bind({
    required int port,
    required String certificate,
    required String privateKey,
    required CompanionRequests requests,
  }) async {
    final server = await const HttpCompanionServerClient().bind(
      port: 0,
      certificate: certificate,
      privateKey: privateKey,
      requests: requests,
    );
    this.port = server.port;
    return server;
  }
}

/// The device's end of a link.
class _Link {
  new(this._socket)
    : _messages = StreamIterator(
        _socket.cast<String>().map(CompanionCodec.decodeServer),
      );

  final WebSocket _socket;
  final StreamIterator<ServerMessage?> _messages;

  void say(ClientMessage message) =>
      _socket.add(CompanionCodec.encode(message));

  /// The next message of this kind. Those before it are left out.
  Future<T> next<T extends ServerMessage>() async {
    while (await _messages.moveNext()) {
      if (_messages.current case final T message) return message;
    }
    throw StateError('The link ended before a $T came');
  }
}
