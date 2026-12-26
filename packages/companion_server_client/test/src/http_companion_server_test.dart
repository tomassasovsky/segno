import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_server_client/companion_server_client.dart';
import 'package:test/test.dart';

import '../helpers/helpers.dart';

typedef _Answer = ({int status, HttpHeaders headers, List<int> body});

void main() {
  group(HttpCompanionServerClient, () {
    late FakeRequests requests;
    late List<String> log;
    late CompanionServer server;
    late HttpClient http;

    setUp(() async {
      requests = FakeRequests();
      log = [];
      server = await HttpCompanionServerClient(log: log.add)
          .bind(port: 0, requests: requests);
      http = HttpClient();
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

    final pairAsk = utf8.encode(
      File('../companion_protocol/test/fixtures/v1/http_pair_ask.json')
          .readAsStringSync(),
    );

    Future<void> expectAnswers() async =>
        expect((await ask('/hello')).status, HttpStatus.ok);

    group('bind', () {
      test('says where devices reach it, not where only it does', () {
        expect(server.port, isPositive);
        expect(server.addresses, isNot(contains('127.0.0.1')));
      });

      test('throws a $CompanionBindException for a taken port', () async {
        await expectLater(
          const HttpCompanionServerClient().bind(
            port: server.port,
            requests: requests,
          ),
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

        server = await const HttpCompanionServerClient().bind(
          port: port,
          requests: requests,
        );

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
      test('pairs with what the device sent', () async {
        const accepted = PairAccepted(
          consoleId: 'c0',
          consoleName: 'Segno',
          deviceId: 'tablet',
          token: 'new-token',
        );
        requests.pairReply = accepted;

        final answer = await ask(
          '/pair',
          method: 'POST',
          token: null,
          body: pairAsk,
        );

        expect(answer.status, HttpStatus.ok);
        expect(
          PairAccepted.fromJson(
            CompanionCodec.decodeBody(utf8.decode(answer.body)),
          ),
          accepted,
        );
        expect(
          requests.pairAsks.single.toJson(),
          jsonDecode(utf8.decode(pairAsk)),
        );
      });

      for (final reason in const [
        RouteReason.pairingClosed,
        RouteReason.wrongCode,
        RouteReason.slowDown,
      ]) {
        test('says ${reason.name}', () async {
          requests.pairReply = PairRefused(reason);

          expect(
            await ask('/pair', method: 'POST', body: pairAsk),
            refuses(reason),
          );
        });
      }

      test('refuses a body that is not the protocol', () async {
        for (final body in [
          utf8.encode(''),
          utf8.encode('{"code": 1}'),
          utf8.encode('[]'),
          [0xff, 0xfe, 0x00],
        ]) {
          expect(
            await ask('/pair', method: 'POST', body: body),
            refuses(RouteReason.badMessage),
          );
        }
        expect(requests.pairAsks, isEmpty);
      });

      test('refuses a body over 4 KiB', () async {
        final long = utf8.encode('{"code": "${'1' * 5000}"}');

        expect(
          await ask('/pair', method: 'POST', body: long),
          refuses(
            RouteReason.badMessage,
            status: HttpStatus.requestEntityTooLarge,
          ),
        );
        expect(requests.pairAsks, isEmpty);
      });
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
          'POST /pair HTTP/1.1\r\nContent-Length: -5\r\n\r\n',
          'POST /pair HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n',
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
        for (final start in ['GET /hel', 'POST /pair HTTP/1.1\r\nCont']) {
          final client = await RawClient.connect(server.port);
          client.say(start);
          await client.socket.close();
          await client.ended;
        }

        await expectAnswers();
      });

      test('and drops a request that does not arrive in 5 s', () async {
        final clock = Stopwatch()..start();
        final silent = await RawClient.connect(server.port);
        final noHead = await RawClient.connect(server.port);
        noHead.say('GET /hello HTTP/1.1\r\nHost: se');
        final noBody = await RawClient.connect(server.port);
        noBody.say('POST /pair HTTP/1.1\r\nContent-Length: 100\r\n\r\n{');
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
