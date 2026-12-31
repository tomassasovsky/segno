import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_server_client/companion_server_client.dart';
import 'package:companion_server_client/src/guarded_server_socket.dart';
import 'package:companion_server_client/src/stranger_rate.dart';
import 'package:test/test.dart';

import '../helpers/helpers.dart';

typedef _Answer = ({int status, HttpHeaders headers, List<int> body});

/// The first message of a device in a TLS handshake.
Future<Uint8List> _firstMessage() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  SecureSocket.connect(server.address, server.port).ignore();
  final socket = await server.first;
  final message = await socket.first;
  socket.destroy();
  return message;
}

void main() {
  group(HttpCompanionServerClient, () {
    late FakeRequests requests;
    late List<String> log;
    late CompanionServer server;
    late HttpClient http;

    setUp(() async {
      requests = FakeRequests();
      log = [];
      server = await openServer(requests, log: log.add);
      http = tlsClient();
    });

    tearDown(() async {
      http.close(force: true);
      await server.close();
    });

    Future<_Answer> ask(
      String path, {
      String method = 'GET',
      String? token = FakeRequests.token,
      Map<String, String> headers = const {},
      List<int>? body,
    }) async {
      final request = await http.open(method, '127.0.0.1', server.port, path);
      if (token != null) request.headers.set('authorization', 'Bearer $token');
      headers.forEach(request.headers.set);
      if (body != null) request.add(body);
      final response = await request.close();
      return (
        status: response.statusCode,
        headers: response.headers,
        body: await response.expand((bytes) => bytes).toList(),
      );
    }

    Matcher refuses(RouteReason reason, {int? status}) => isA<_Answer>()
        .having((it) => it.status, 'status', status ?? reason.status)
        .having((it) => jsonDecode(utf8.decode(it.body)), 'body', {
          'reason': reason.name,
        });

    List<int> fixture(String name) =>
        File('../companion_protocol/test/fixtures/v2/$name.json')
            .readAsBytesSync();
    final startAsk = fixture('http_pair_start_ask');
    final finishAsk = fixture('http_pair_finish_ask');

    Future<void> expectAnswers() async =>
        expect((await ask('/hello')).status, HttpStatus.ok);

    group('bind', () {
      test('says where devices reach it, not where only it does', () {
        expect(server.port, isPositive);
        expect(server.addresses, isNot(contains('127.0.0.1')));
      });

      test('shows the certificate it was given', () async {
        final socket = await SecureSocket.connect(
          '127.0.0.1',
          server.port,
          onBadCertificate: (_) => true,
        );
        addTearDown(socket.destroy);

        expect(socket.peerCertificate!.der, certificate.der);
      });

      test('throws a $CompanionBindException for a taken port', () async {
        await expectLater(
          openServer(requests, port: server.port),
          throwsA(
            isA<CompanionBindException>().having(
              (e) => '$e',
              'text',
              contains('address'),
            ),
          ),
        );
      });

      test('can open the port again once it is closed', () async {
        final port = server.port;
        await server.close();

        server = await openServer(requests, port: port);

        expect(server.port, port);
        await expectAnswers();
      });
    });

    group('hello', () {
      test('answers anyone', () async {
        final answer = await ask('/hello', token: null);

        expect(answer.status, HttpStatus.ok);
        expect(answer.headers.contentType?.mimeType, 'application/json');
        expect(
          HelloReply.fromJson(
            CompanionCodec.decodeBody(utf8.decode(answer.body)),
          ),
          requests.hello(),
        );
      });

      test('answers no web page, and lets none read an answer', () async {
        final refused = await ask('/hello', headers: {'origin': 'http://a.b'});
        expect(
          refused,
          refuses(RouteReason.badMessage, status: HttpStatus.forbidden),
        );

        final answer = await ask('/hello');
        expect(answer.headers['access-control-allow-origin'], isNull);
      });
    });

    group('pair', () {
      test('begins with what the device sent', () async {
        final started = PairStarted(
          exchangeId: 'exchange-1',
          message: Uint8List.fromList([1, 2]),
        );
        requests.startReply = started;

        final answer = await ask(
          '/pair/start',
          method: 'POST',
          token: null,
          body: startAsk,
        );

        expect(answer.status, HttpStatus.ok);
        expect(
          PairStarted.fromJson(
            CompanionCodec.decodeBody(utf8.decode(answer.body)),
          ),
          started,
        );
        expect(requests.pairAddresses, ['127.0.0.1']);
        expect(
          requests.pairAsks.single.toJson(),
          jsonDecode(utf8.decode(startAsk)),
        );
      });

      test('ends with what the device sent', () async {
        final finished = PairFinished(
          proof: Uint8List.fromList([3, 4]),
          accepted: const PairAccepted(
            consoleName: 'Segno',
            deviceId: 'tablet',
            token: 'new-token',
          ),
        );
        requests.finishReply = finished;

        final answer = await ask(
          '/pair/finish',
          method: 'POST',
          token: null,
          body: finishAsk,
        );

        expect(answer.status, HttpStatus.ok);
        expect(
          PairFinished.fromJson(
            CompanionCodec.decodeBody(utf8.decode(answer.body)),
          ),
          finished,
        );
        expect(
          requests.pairAsks.single.toJson(),
          jsonDecode(utf8.decode(finishAsk)),
        );
      });

      for (final (path, body) in [
        ('/pair/start', startAsk),
        ('/pair/finish', finishAsk),
      ]) {
        for (final reason in const [
          RouteReason.pairingClosed,
          RouteReason.wrongCode,
          RouteReason.slowDown,
        ]) {
          test('says ${reason.name} at $path', () async {
            requests
              ..startReply = PairRefused(reason)
              ..finishReply = PairRefused(reason);

            expect(
              await ask(path, method: 'POST', body: body),
              refuses(reason),
            );
          });
        }

        test('refuses a body at $path that is not the protocol', () async {
          for (final body in [
            utf8.encode(''),
            utf8.encode('{"message": 1, "proof": 1}'),
            utf8.encode('[]'),
            [0xff, 0xfe, 0x00],
          ]) {
            expect(
              await ask(path, method: 'POST', body: body),
              refuses(RouteReason.badMessage),
            );
          }
          expect(requests.pairAsks, isEmpty);
        });

        test('refuses a body over 4 KiB at $path', () async {
          final long = utf8.encode('{"message": "${'1' * 5000}"}');

          expect(
            await ask(path, method: 'POST', body: long),
            refuses(
              RouteReason.badMessage,
              status: HttpStatus.requestEntityTooLarge,
            ),
          );
          expect(requests.pairAsks, isEmpty);
        });
      }
    });

    group('every other route', () {
      const routes = ['/ws', '/takes/t1/files', '/takes/t1/peaks'];

      test('needs a token the console knows', () async {
        for (final path in [...routes, '/takes/t1/files/performance.json']) {
          for (final headers in const [
            <String, String>{},
            {'authorization': 'Bearer nobody'},
            {'authorization': FakeRequests.token},
            {'authorization': 'Bearer '},
          ]) {
            expect(
              await ask(path, token: null, headers: headers),
              refuses(RouteReason.unknownDevice),
              reason: '$path $headers',
            );
          }
        }
      });

      test('refuses other methods and other paths', () async {
        for (final path in ['/hello', ...routes]) {
          expect(
            await ask(path, method: 'DELETE'),
            refuses(
              RouteReason.badMessage,
              status: HttpStatus.methodNotAllowed,
            ),
            reason: path,
          );
        }
        for (final path in ['/', '/takes', '/takes/t1', '/hello/', '/%ff']) {
          expect(await ask(path), refuses(RouteReason.notFound), reason: path);
        }
      });
    });

    group('peaks', () {
      test('are the bytes', () async {
        final bytes = Uint8List.fromList(List.generate(512, (i) => i % 256));
        requests.peaksReply = PeaksReady(bytes);

        final answer = await ask('/takes/t1/peaks');

        expect(answer.status, HttpStatus.ok);
        expect(answer.body, bytes);
      });

      test('say when to try again', () async {
        for (final reason in [RouteReason.takeRunning, RouteReason.playing]) {
          requests.peaksReply = PeaksRefused(reason);

          final answer = await ask('/takes/t1/peaks');

          expect(answer, refuses(reason));
          expect(answer.headers.value('retry-after'), '5');
        }
        requests.peaksReply = const PeaksRefused(RouteReason.notFound);
        final answer = await ask('/takes/t1/peaks');
        expect(answer, refuses(RouteReason.notFound));
        expect(answer.headers.value('retry-after'), isNull);
      });
    });

    group('files', () {
      test('are listed without their place on the console', () async {
        const take = ServedTake(
          sampleRate: 48000,
          files: [
            ServedFile(
              name: 'events.log',
              path: '/data/secret-place/events.log',
              bytes: 9,
              etag: '"9-1"',
            ),
          ],
        );
        requests.takes['t1'] = take;

        final answer = await ask('/takes/t1/files');

        final body = utf8.decode(answer.body);
        expect(
          TakeFilesReply.fromJson(CompanionCodec.decodeBody(body)),
          take.toReply(),
        );
        expect(body, isNot(contains('secret-place')));
      });

      test('are not there for a take nobody knows', () async {
        expect(await ask('/takes/nobody/files'), refuses(RouteReason.notFound));
      });
    });

    group('goes on answering', () {
      test('after a question that breaks, and logs no secret', () async {
        requests.failure = const FormatException(
          'token ${FakeRequests.token} code 123456',
        );
        await expectLater(ask('/hello'), throwsA(isA<HttpException>()));
        await expectLater(
          ask('/takes/t1/files'),
          throwsA(isA<HttpException>()),
        );

        requests.failure = null;
        await expectAnswers();
        expect(log, hasLength(2));
        expect(log.first, contains('FormatException'));
        expect(log.join(), isNot(contains(FakeRequests.token)));
        expect(log.join(), isNot(contains('123456')));
      });

      test('after input that is not HTTP', () async {
        for (final garbage in [
          '\x00\xff\x16\x03\x01',
          'GET\r\n\r\n',
          'GET http://[ HTTP/1.1\r\n\r\n',
          'GET /hello HTTP/9.9\r\n\r\n',
          'POST /pair/start HTTP/1.1\r\nContent-Length: -5\r\n\r\n',
          'POST /pair/start HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n',
          'GET /hello HTTP/1.1\r\nAuthorization: a\r\nAuthorization: b\r\n\r\n',
          '\r\n' * 1000,
        ]) {
          final client = await RawClient.connect(server.port);
          client.say(garbage);
          await client.socket.flush();
          client.socket.destroy();
        }

        await expectAnswers();
      });

      test('after a head too long to be one', () async {
        final client = await RawClient.connect(server.port);
        client.say('GET /hello HTTP/1.1\r\nX: ${'x' * 1100000}');

        await client.ended;
        await expectAnswers();
      });

      test('after a connection that half closes', () async {
        for (final start in ['GET /hel', 'POST /pair/start HTTP/1.1\r\nCont']) {
          final client = await RawClient.connect(server.port);
          client.say(start);
          await client.socket.close();
          await client.ended;
        }

        await expectAnswers();
      });

      test('while a device holds more connections than it may', () async {
        final tablet = await RawClient.connect(server.port);
        tablet.upgrade(token: FakeRequests.token);
        await requests.nextLink();
        var isLinked = true;
        unawaited(tablet.ended.whenComplete(() => isLinked = false));
        final flood = <RawClient>[];
        for (var i = 0; i < 300; i++) {
          try {
            flood.add(await RawClient.connect(server.port));
          } on IOException {
            // It was ended before its handshake.
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));

        // The link is one of those that stay.
        expect(flood, hasLength(kMaxConnectionsPerAddress - 1));
        expect(isLinked, isTrue);

        for (final client in flood) {
          client.socket.destroy();
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await expectAnswers();
      });

      test('and answers a device that asks without a pause only so '
          'often', () async {
        var answers = 0;
        final clock = Stopwatch()..start();
        for (var i = 0; i < 100; i++) {
          try {
            await ask('/hello', token: null);
            answers++;
          } on IOException {
            // It was dropped.
          }
          // A paired device is always answered.
          if (i % 25 == 0) await expectAnswers();
        }

        final seconds = clock.elapsed.inSeconds + 2;
        expect(
          answers,
          lessThanOrEqualTo(seconds * kMaxStrangerRequestsPerAddress),
        );
      });

      test('while devices begin a handshake and go silent', () async {
        final clock = Stopwatch()..start();
        final whole = await _firstMessage();
        final silent = <Future<void>>[];
        for (final said in [<int>[], whole.sublist(0, 1), whole]) {
          final socket = await Socket.connect('127.0.0.1', server.port);
          addTearDown(socket.destroy);
          socket.add(said);
          silent.add(socket.drain<void>());
        }
        await expectAnswers();
        expect(clock.elapsed, lessThan(kHandshakeLimit));

        await silent.wait;
        expect(
          clock.elapsed,
          allOf(
            greaterThan(kHandshakeLimit),
            lessThan(kHandshakeLimit + const Duration(seconds: 1)),
          ),
        );
      });

      test('and says nothing to a device that does not encrypt', () async {
        final socket = await Socket.connect('127.0.0.1', server.port);
        addTearDown(socket.destroy);
        socket.write('GET /hello HTTP/1.1\r\nHost: segno\r\n\r\n');

        final heard = await socket.expand((bytes) => bytes).toList();
        expect(latin1.decode(heard), isNot(contains('HTTP')));
        await expectAnswers();
      });

      test('and drops a request that does not arrive in 5 s', () async {
        final clock = Stopwatch()..start();
        final silent = await RawClient.connect(server.port);
        final noHead = await RawClient.connect(server.port);
        noHead.say('GET /hello HTTP/1.1\r\nHost: se');
        final noBody = await RawClient.connect(server.port);
        noBody.say('POST /pair/start HTTP/1.1\r\nContent-Length: 100\r\n\r\n{');
        // Its answer waits for the rest of the request.
        final wrongBody = await RawClient.connect(server.port);
        wrongBody.say('PUT /hello HTTP/1.1\r\nContent-Length: 100\r\n\r\n{');

        await [silent.ended, noHead.ended, noBody.ended, wrongBody.ended].wait;

        expect(clock.elapsed, lessThan(const Duration(seconds: 9)));
        expect(requests.pairAsks, isEmpty);
        await expectAnswers();
      });
    });
  });
}
