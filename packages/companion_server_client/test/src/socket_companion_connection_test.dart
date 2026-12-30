import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_server_client/companion_server_client.dart';
import 'package:companion_server_client/src/socket_companion_connection.dart';
import 'package:test/test.dart';

import '../helpers/helpers.dart';

void main() {
  group(SocketCompanionConnection, () {
    const hello = ClientHello(app: '1.0.0', language: 'en');
    const welcome = Welcome(consoleId: 'c0', consoleName: 'Segno', boot: 'b');
    late FakeRequests requests;
    late List<String> log;
    late CompanionServer server;

    setUp(() async {
      requests = FakeRequests();
      log = [];
      server = await HttpCompanionServerClient(log: log.add)
          .bind(port: 0, requests: requests);
    });

    tearDown(() => server.close());

    Future<WebSocket> connect({String token = FakeRequests.token}) async {
      final socket = await WebSocket.connect(
        'ws://127.0.0.1:${server.port}/ws',
        headers: {'authorization': 'Bearer $token'},
      );
      addTearDown(socket.close);
      return socket;
    }

    /// A device and the console's side of its link.
    Future<(WebSocket, CompanionConnection)> open({
      String token = FakeRequests.token,
    }) async {
      final device = await connect(token: token);
      return (device, await requests.nextLink());
    }

    ServerMessage decode(Object? frame) =>
        CompanionCodec.decodeServer(frame! as String)!;

    Future<List<ServerMessage>> saidTo(WebSocket device) =>
        device.map(decode).toList();

    Future<void> expectAnswers() async {
      final (device, link) = await open(token: FakeRequests.phoneToken);
      link.sendAll(Stream.value(welcome)).ignore();
      expect(decode(await device.first), welcome);
    }

    group('opening', () {
      test('packs nothing, also for a device that asks for it', () async {
        final client = await RawClient.connect(server.port)
          ..say(
            'GET /ws HTTP/1.1\r\n'
            'Authorization: Bearer ${FakeRequests.token}\r\n'
            'Connection: Upgrade\r\n'
            'Upgrade: websocket\r\n'
            'Sec-WebSocket-Version: 13\r\n'
            'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
            'Sec-WebSocket-Extensions: permessage-deflate\r\n'
            '\r\n',
          );

        expect((await requests.nextLink()).deviceId, 'tablet');
        await server.close();
        await client.ended;
        final head = client.heard.toLowerCase();
        expect(head, startsWith('http/1.1 101 '));
        // The key and its answer are the example of RFC 6455.
        expect(client.heard, contains('s3pPLMBiTxaQ9kYGzzhZRbK+xOo='));
        expect(head, isNot(contains('sec-websocket-extensions')));
      });

      test('needs a token the console knows', () async {
        await expectLater(
          connect(token: 'nobody'),
          throwsA(
            isA<WebSocketException>().having(
              (e) => e.httpStatusCode,
              'status',
              HttpStatus.unauthorized,
            ),
          ),
        );
      });

      test('needs room for one more device', () async {
        requests.hasRoom = false;

        await expectLater(
          connect(),
          throwsA(
            isA<WebSocketException>().having(
              (e) => e.httpStatusCode,
              'status',
              HttpStatus.tooManyRequests,
            ),
          ),
        );
      });

      test('needs the question for it', () async {
        final http = HttpClient();
        addTearDown(http.close);
        final request = await http.get('127.0.0.1', server.port, '/ws');
        request.headers.set('authorization', 'Bearer ${FakeRequests.token}');

        final response = await request.close();

        expect(response.statusCode, HttpStatus.badRequest);
      });

      test('cuts a link that nobody wants to hold', () async {
        requests.onConnected = (_) => throw const FormatException('no');
        final device = await connect();

        await device.drain<void>();

        expect(log.single, contains('FormatException'));
        requests.onConnected = null;
        await expectAnswers();
      });
    });

    group('messages', () {
      test('are what the device says', () async {
        final (device, link) = await open();
        final heard = link.messages.toList();
        final said = [
          for (final file in Directory(
            '../companion_protocol/test/fixtures/v1',
          ).listSync().whereType<File>())
            if (file.uri.pathSegments.last case final name
                when name.startsWith('do_') ||
                    name == 'client_hello.json' ||
                    name == 'client_watch.json')
              file.readAsStringSync(),
        ];

        await device.addStream(Stream.fromIterable(said));
        await device.close();

        expect(await heard, [
          for (final frame in said) CompanionCodec.decodeClient(frame),
        ]);
      });

      test('wait while the listener pauses, and none is lost', () async {
        final (device, link) = await open();
        final heard = <ClientMessage>[];
        final subscription = link.messages.listen(heard.add);
        addTearDown(subscription.cancel);
        device.add(CompanionCodec.encode(hello));
        while (heard.isEmpty) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }

        subscription.pause();
        const watch = Watch(CompanionPage.mix);
        final frame = CompanionCodec.encode(watch);
        for (var i = 0; i < 100; i++) {
          device.add(frame);
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(heard, [hello]);

        subscription.resume();
        await device.close();
        await subscription.asFuture<void>();
        expect(heard, [hello, for (var i = 0; i < 100; i++) watch]);
      });

      final bad = <String, Object>{
        'no JSON': '{',
        'no message': '{"t":"dance"}',
        'a field short': '{"t":"hello"}',
        'binary': [1, 2, 3],
        'too long': '"${'x' * (64 * 1024)}"',
        // 30000 characters, 90000 bytes.
        'too long in bytes': '{"t":"clock","t1":1,"x":"${'€' * 30000}"}',
      };
      for (final MapEntry(key: what, value: frame) in bad.entries) {
        test('end with badMessage for a frame that is $what', () async {
          final (device, link) = await open();
          final heard = link.messages.toList();
          final states = StreamController<ServerMessage>()..add(welcome);
          final sending = link.sendAll(states.stream);
          final said = saidTo(device);

          device
            ..add(frame)
            ..add(CompanionCodec.encode(hello));

          expect(await heard, isEmpty);
          expect(await said, [welcome, const ServerBye(ByeReason.badMessage)]);
          await sending;
          expect(states.hasListener, isFalse);
          await expectAnswers();
        });
      }

      test('end for a frame that would fill the memory', () async {
        final (device, link) = await open();
        final heard = link.messages.toList();

        device.add('x' * (2 * 1024 * 1024));

        expect(await heard, isEmpty);
        await device.drain<void>();
        await expectAnswers();
      });

      test('end for a message whose frames would fill the memory', () async {
        final client = await RawClient.connect(server.port)
          ..upgrade(token: FakeRequests.token);
        final heard = (await requests.nextLink()).messages.toList();
        // 64 KiB, not the last of its message, with a mask of zeros.
        List<int> frame(int opcode) => [
          ...[opcode, 0x80 | 127, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0],
          ...List.filled(64 * 1024, 0x20),
        ];

        client.socket.add(frame(1));
        for (var i = 0; i < 64; i++) {
          client.socket.add(frame(0));
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }

        // Long before the device counts as silent.
        await client.ended.timeout(const Duration(seconds: 2));
        expect(await heard, isEmpty);
        await expectAnswers();
      });

      test('go on past that size when each is whole', () async {
        final (device, link) = await open();
        final heard = link.messages.toList();
        final frame = CompanionCodec.encode(hello).padRight(60 * 1024);

        await device.addStream(Stream.fromIterable(List.filled(50, frame)));
        await device.close();

        expect(await heard, List.filled(50, hello));
      });

      test('end with a device that vanishes', () async {
        final client = await RawClient.connect(server.port)
          ..upgrade(token: FakeRequests.token);
        final link = await requests.nextLink();
        final sending = link.sendAll(StreamController<ServerMessage>().stream);

        client.socket.destroy();

        expect(await link.messages.toList(), isEmpty);
        await sending;
      });
    });

    group('the clock', () {
      test('is answered with when it came and when it left', () async {
        final (device, link) = await open();
        final heard = link.messages.toList();
        link.sendAll(Stream.multi((states) => states.add(welcome))).ignore();
        final said = StreamIterator(device.map(decode));
        await said.moveNext();

        final before = Timeline.now;
        device.add(CompanionCodec.encode(const ClockAsk(42)));
        await said.moveNext();
        final after = Timeline.now;

        final reply = said.current as ClockReply;
        expect(reply.t1, 42);
        expect(reply.t2, inInclusiveRange(before, reply.t3));
        expect(reply.t3, inInclusiveRange(reply.t2, after));
        await device.close();
        // It is the server's matter alone.
        expect(await heard, isEmpty);
      });

      test('waits for the first word of the console', () async {
        final (device, link) = await open();
        link.messages.listen(null);
        final said = StreamIterator(device.map(decode));
        device.add(CompanionCodec.encode(const ClockAsk(42)));
        await Future<void>.delayed(const Duration(milliseconds: 60));

        link.sendAll(Stream.multi((states) => states.add(welcome))).ignore();

        await said.moveNext();
        expect(said.current, welcome);
        await said.moveNext();
        // The wait is in the answer, so it does not spoil the measure.
        final reply = said.current as ClockReply;
        expect(reply.t3 - reply.t2, greaterThan(20000));
      });
    });

    group('sendAll', () {
      test('sends each message as the protocol writes it', () async {
        final (device, link) = await open();
        link.messages.listen(null);
        final frames = [
          for (final file in Directory(
            '../companion_protocol/test/fixtures/v1',
          ).listSync().whereType<File>())
            if (file.uri.pathSegments.last.startsWith('server_'))
              file.readAsStringSync(),
        ];
        final said = device.toList();

        await link.sendAll(
          Stream.fromIterable([for (final frame in frames) decode(frame)]),
        );
        await link.close();

        expect(
          [for (final frame in await said) jsonDecode(frame as String)],
          [for (final frame in frames) jsonDecode(frame)],
        );
      });

      test('stops asking a device that does not read, and drops it 6 s '
          'later', () async {
        final client = await RawClient.connect(server.port);
        client
          ..upgrade(token: FakeRequests.token)
          ..stopReading();
        final link = await requests.nextLink();
        final messages = link.messages.toList();
        final big = Welcome(
          consoleId: 'c0',
          consoleName: 'x' * 100000,
          boot: 'b',
        );
        var asked = 0;
        var isOver = false;
        Stream<ServerMessage> states() async* {
          try {
            while (true) {
              asked++;
              yield big;
            }
          } finally {
            isOver = true;
          }
        }

        final clock = Stopwatch()..start();
        final sending = link.sendAll(states());
        await Future<void>.delayed(const Duration(seconds: 2));
        final stoppedAt = asked;
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(asked, stoppedAt);
        // The system's buffers, and no more.
        expect(asked * 100000, lessThan(20 * 1024 * 1024));

        await sending;
        await messages;

        expect(asked, stoppedAt);
        expect(isOver, isTrue);
        expect(
          clock.elapsed,
          allOf(
            greaterThan(const Duration(seconds: 5)),
            lessThan(const Duration(seconds: 9)),
          ),
        );
        await expectAnswers();
      });

      test('goes on when a slow device has read', () async {
        final client = await RawClient.connect(server.port);
        client
          ..upgrade(token: FakeRequests.token)
          ..stopReading();
        final link = await requests.nextLink();
        link.messages.listen(null);
        final big = Welcome(
          consoleId: 'c0',
          consoleName: 'x' * 100000,
          boot: 'b',
        );
        const count = 200;
        final sending = link.sendAll(
          Stream.fromIterable([for (var i = 0; i < count; i++) big]),
        );
        await Future<void>.delayed(const Duration(milliseconds: 500));

        client.resumeReading();
        await sending;
        await link.close();
        await client.ended;

        expect(client.heard.length, greaterThan(count * 100000));
      });

      test('ends the link when the messages break', () async {
        final (device, link) = await open();
        link.messages.listen(null);
        final said = saidTo(device);

        Stream<ServerMessage> states() async* {
          yield welcome;
          throw const FormatException(FakeRequests.token);
        }

        await link.sendAll(states());

        expect(await said, [welcome]);
        expect(log.single, contains('FormatException'));
        expect(log.single, isNot(contains(FakeRequests.token)));
      });

      test('ends the link at a value that JSON cannot write', () async {
        final (device, link) = await open();
        link.messages.listen(null);
        final said = saidTo(device);

        await link.sendAll(
          Stream.fromIterable([
            welcome,
            const Anchors(
              at: 1,
              tracks: {
                0: LoopAnchor(at: 1, position: double.nan, lapMicros: 1),
              },
            ),
          ]),
        );

        expect(await said, [welcome]);
        expect(log.single, contains('JsonUnsupportedObjectError'));
      });

      test('does nothing on a link that has ended', () async {
        final (device, link) = await open();
        await device.close();
        await link.messages.drain<void>();
        final states = StreamController<ServerMessage>();

        await link.sendAll(states.stream);

        expect(states.hasListener, isFalse);
      });
    });

    group('close', () {
      test('says the last word first', () async {
        final (device, link) = await open();
        final heard = link.messages.toList();
        final said = saidTo(device);
        final clock = Stopwatch()..start();

        await link.sendAll(
          Stream.fromIterable([
            welcome,
            const ServerBye(ByeReason.shuttingDown),
          ]),
        );
        await link.close();

        expect(await said, [welcome, const ServerBye(ByeReason.shuttingDown)]);
        expect(await heard, isEmpty);
        // A device that answers does not take the whole second.
        expect(clock.elapsed, lessThan(const Duration(seconds: 1)));
        await link.close();
      });

      test('says it also while the listener pauses', () async {
        final (device, link) = await open();
        link.messages.listen(null).pause();
        final said = saidTo(device);

        await link.sendAll(Stream.value(const ServerBye(ByeReason.forgotten)));
        await link.close();

        expect(await said, [const ServerBye(ByeReason.forgotten)]);
      });

      test('cuts a device that does not take it in 1 s', () async {
        final client = await RawClient.connect(server.port);
        client
          ..upgrade(token: FakeRequests.token)
          ..stopReading();
        final link = await requests.nextLink();
        final messages = link.messages.toList();
        link
            .sendAll(
              Stream.fromIterable([
                for (var i = 0; i < 200; i++)
                  Welcome(
                    consoleId: 'c0',
                    consoleName: 'x' * 100000,
                    boot: 'b',
                  ),
              ]),
            )
            .ignore();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        final clock = Stopwatch()..start();

        await link.close();

        expect(clock.elapsed, greaterThan(const Duration(milliseconds: 900)));
        expect(clock.elapsed, lessThan(const Duration(seconds: 4)));
        await messages;
        client.resumeReading();
        await client.ended;
      });
    });

    test('ends after 6 s in which the device says nothing', () async {
      final (device, link) = await open();
      final clock = Stopwatch()..start();
      link.messages.listen(null);
      await Future<void>.delayed(const Duration(seconds: 2));
      device.add(CompanionCodec.encode(const ClockAsk(1)));

      await device.drain<void>();

      expect(clock.elapsed, greaterThan(const Duration(milliseconds: 7500)));
      expect(clock.elapsed, lessThan(const Duration(seconds: 12)));
    });

    test('is not silent while the console does not listen', () async {
      final (device, link) = await open();
      final heard = <ClientMessage>[];
      final subscription = link.messages.listen(heard.add)..pause();
      addTearDown(subscription.cancel);
      device.add(CompanionCodec.encode(hello));
      await Future<void>.delayed(const Duration(seconds: 7));

      subscription.resume();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(heard, [hello]);
      expect(device.readyState, WebSocket.open);
    });

    test('does not outlive a server that closes as it opens', () async {
      requests
        ..onMayConnect = (() => server.close().ignore())
        ..onConnected = ((_) => fail('nobody is there for it'));
      final client = await RawClient.connect(server.port)
        ..upgrade(token: FakeRequests.token);

      await client.ended;

      expect(log, isEmpty);
    });

    test('ends with the server', () async {
      final (tablet, link) = await open();
      final (phone, _) = await open(token: FakeRequests.phoneToken);
      final heard = link.messages.toList();

      await server.close();

      await [tablet.drain<void>(), phone.drain<void>()].wait;
      expect(await heard, isEmpty);
    });
  });
}
