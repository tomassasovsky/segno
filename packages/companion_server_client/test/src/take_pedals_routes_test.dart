import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_server_client/companion_server_client.dart';
import 'package:companion_server_client/src/take_downloads.dart';
import 'package:test/test.dart';

import '../helpers/helpers.dart';

typedef _Answer = ({int status, List<int> body});

const int _megabyte = 1024 * 1024;
const _remade = '/takes/t1/remade/track:0/5d41402a';
const TakeBoard _board = TakeBoard(
  board: BoardInfo(sound: BoardSound(changed: false), runs: []),
  knobs: KnobsInfo({}),
);

void main() {
  group('The pedals of a take', () {
    late Directory folder;
    late FakeRequests requests;
    late List<String> log;
    late CompanionServer server;
    late HttpClient http;

    setUp(() async {
      folder = Directory.systemTemp.createTempSync('remade');
      requests = FakeRequests();
      log = [];
      server = await openServer(requests, log: log.add);
      http = tlsClient();
    });

    tearDown(() async {
      http.close(force: true);
      await server.close();
      folder.deleteSync(recursive: true);
    });

    Future<_Answer> ask(
      String path, {
      List<int>? body,
      String token = FakeRequests.token,
    }) async {
      final request = await http.open(
        body == null ? 'GET' : 'POST',
        '127.0.0.1',
        server.port,
        path,
      );
      request.headers.set('authorization', 'Bearer $token');
      if (body != null) request.add(body);
      final response = await request.close();
      return (
        status: response.statusCode,
        body: await response.expand((bytes) => bytes).toList(),
      );
    }

    Matcher refuses(RouteReason reason, {int? status}) => isA<_Answer>()
        .having((it) => it.status, 'status', status ?? reason.status)
        .having((it) => jsonDecode(utf8.decode(it.body)), 'body', {
          'reason': reason.name,
        });

    Map<String, Object?> jsonOf(_Answer answer) {
      expect(answer.status, HttpStatus.ok);
      return CompanionCodec.decodeBody(utf8.decode(answer.body));
    }

    /// Asks for [path] and takes nothing after the first bytes.
    Future<RawClient> stall(String path) async {
      final client = await RawClient.connect(server.port);
      client.say(
        'GET $path HTTP/1.1\r\n'
        'Authorization: Bearer ${FakeRequests.token}\r\n'
        '\r\n',
      );
      while (client.heard.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      client.stopReading();
      return client;
    }

    Future<void> expectCutShort(RawClient client, int count) async {
      client.resumeReading();
      await client.ended;
      expect(client.heard.length, lessThan(count));
    }

    test('need a token the console knows, and the right method', () async {
      final body = utf8.encode(CompanionCodec.encode(const PedalsAsk({})));
      for (final (path, sent, wrong) in [
        ('/takes/t1/pedals', null, body),
        ('/takes/t1/pedals/track:0', body, null),
        (_remade, null, body),
        ('$_remade/0', null, body),
      ]) {
        expect(
          await ask(path, body: sent, token: 'nobody'),
          refuses(RouteReason.unknownDevice),
          reason: path,
        );
        expect(
          await ask(path, body: wrong),
          refuses(RouteReason.badMessage, status: HttpStatus.methodNotAllowed),
          reason: path,
        );
      }
      expect(requests.pedalAsks, isEmpty);
      expect(requests.remadeAsks, isEmpty);
    });

    group('are read', () {
      test('in the language of the app', () async {
        requests.pedals = const TakePedalsReply({'track:0': _board});

        final answer = await ask('/takes/t1/pedals?language=es');

        expect(TakePedalsReply.fromJson(jsonOf(answer)), requests.pedals);
        expect(requests.pedalAsks, [('t1', 'es')]);
      });

      test('in English for a language the console does not have', () async {
        for (final query in ['', '?language=de', '?language=%ff', '?a=es']) {
          await ask('/takes/t1/pedals$query');
        }

        expect(requests.pedalAsks, List.filled(4, ('t1', 'en')));
      });

      test('not of a take that is not there', () async {
        expect(await ask('/takes/t1/pedals'), refuses(RouteReason.notFound));
      });
    });

    group('are changed', () {
      const pedals = PedalsAsk({
        'loop:0:0': [
          TakePedal('a', on: false, values: {0: 0.25}),
        ],
        'track:0': [],
      });
      final body = utf8.encode(CompanionCodec.encode(pedals));

      test('as the device asks, and answers the board', () async {
        requests.board = _board;

        final answer = await ask(
          '/takes/t1/pedals/track:0?language=es',
          body: body,
        );

        expect(TakeBoard.fromJson(jsonOf(answer)), _board);
        expect(requests.pedalAsks, [('t1', 'track:0', pedals, 'es')]);
      });

      test('with a body of 64 KB, and not a longer one', () async {
        requests.board = _board;
        List<int> padded(int length) => [
          ...body,
          ...List.filled(length - body.length, 32),
        ];

        final longest = await ask(
          '/takes/t1/pedals/track:0',
          body: padded(kMaxPedalsAskBytes),
        );
        expect(longest.status, HttpStatus.ok);
        expect(
          await ask(
            '/takes/t1/pedals/track:0',
            body: padded(kMaxPedalsAskBytes + 1),
          ),
          refuses(
            RouteReason.badMessage,
            status: HttpStatus.requestEntityTooLarge,
          ),
        );
        expect(requests.pedalAsks, hasLength(1));
      });

      test('not by what is no ask', () async {
        for (final text in ['', '[]', '{}', '{"chains": {"track:0": [1]}}']) {
          expect(
            await ask('/takes/t1/pedals/track:0', body: utf8.encode(text)),
            refuses(RouteReason.badMessage),
            reason: text,
          );
        }
        expect(requests.pedalAsks, isEmpty);
      });

      test('not by an ask that makes no sense to the console', () async {
        requests.pedalsRefusal = const CompanionFormatException('slot');

        expect(
          await ask('/takes/t1/pedals/track:0', body: body),
          refuses(RouteReason.badMessage),
        );
        expect(log, isEmpty);
      });

      test('not on a track that is not there', () async {
        expect(
          await ask('/takes/t1/pedals/track:0', body: body),
          refuses(RouteReason.notFound),
        );
        expect(requests.pedalAsks, hasLength(1));
        expect(
          await ask('/takes/t1/pedals/..%2Fa', body: body),
          refuses(RouteReason.notFound),
        );
        expect(requests.pedalAsks, hasLength(1));
      });
    });

    group('make a sound', () {
      test('that says how far it is', () async {
        const reply = RemadeReply(
          RemadeState.making,
          frames: 10,
          total: 20,
          sampleRate: 48000,
        );
        requests.remadeReply = reply;

        expect(RemadeReply.fromJson(jsonOf(await ask(_remade))), reply);
        expect(requests.remadeAsks, [('t1', 'track:0', '5d41402a', 'tablet')]);
      });

      test('but not of a take that is not there', () async {
        expect(await ask(_remade), refuses(RouteReason.notFound));
      });

      test('but not while the console records', () async {
        requests
          ..remadeReply = const RemadeReply(RemadeState.ready)
          ..pauseDownloads(paused: true);

        for (final path in [_remade, '$_remade/0']) {
          expect(await ask(path), refuses(RouteReason.takeRunning));
        }
        expect(requests.remadeAsks, isEmpty);
      });

      test('whose name is never a path', () async {
        requests
          ..remadeReply = const RemadeReply(RemadeState.ready)
          ..pieces[0] = const RemadePiece(path: '/x', start: 0, bytes: 1);

        for (final path in [
          '/takes/t1/remade/track:0/..%2F..%2Fsecret',
          '/takes/t1/remade/track:0/%2E%2E',
          '/takes/t1/remade/track:0/a.wav',
          '/takes/t1/remade/track:0/',
          '/takes/t1/remade/..%2Ftrack:0/a',
          '/takes/t1/remade/track:0/a%2F..%2Fb/0',
          '/takes/t1/remade/x/a/0',
          '$_remade/-1',
          '$_remade/0x1',
          '$_remade/',
          '$_remade/99999999999999999999',
        ]) {
          final client = await RawClient.connect(server.port);
          client.say(
            'GET $path HTTP/1.1\r\n'
            'Authorization: Bearer ${FakeRequests.token}\r\n'
            'Connection: close\r\n'
            '\r\n',
          );
          await client.ended;
          expect(client.heard, startsWith('HTTP/1.1 404 '), reason: path);
        }
        expect(requests.remadeAsks, isEmpty);
      });
    });

    group('a piece of a sound', () {
      late File file;
      late Uint8List content;

      /// The sound has [bytes] so far, all of them in piece 0.
      void make(int bytes) {
        final random = Random(1);
        content = Uint8List.fromList([
          for (var i = 0; i < bytes; i++) random.nextInt(256),
        ]);
        file = File('${folder.path}/a.part')..writeAsBytesSync(content);
        requests.pieces[0] = RemadePiece(
          path: file.path,
          start: 0,
          bytes: bytes,
        );
      }

      /// Puts a take beside it, whose file has [bytes].
      void addTake(int bytes) {
        final take = File('${folder.path}/a.wav')
          ..writeAsBytesSync(Uint8List(bytes));
        requests.takes['t1'] = ServedTake(
          sampleRate: 48000,
          files: [
            ServedFile(
              name: 'a.wav',
              path: take.path,
              bytes: bytes,
              etag: '"1"',
            ),
          ],
        );
      }

      test('is its place in a file that still grows', () async {
        make(300000);
        requests.pieces[7] = RemadePiece(
          path: file.path,
          start: 100000,
          bytes: 150000,
        );

        final answer = await ask('$_remade/7');

        expect(answer.status, HttpStatus.ok);
        expect(answer.body, content.sublist(100000, 250000));
        expect(requests.remadeAsks, [
          ('t1', 'track:0', '5d41402a', 7, 'tablet'),
        ]);
      });

      test('is not found until it is ready', () async {
        expect(await ask('$_remade/0'), refuses(RouteReason.notFound));
      });

      test('comes whole when its file gets its name meanwhile', () async {
        make(32 * _megabyte);
        final client = await stall('$_remade/0');
        const headEnd = '\r\n\r\n';
        expect(client.heard, contains(headEnd));
        final head = client.heard.indexOf(headEnd) + headEnd.length;
        file.renameSync('${folder.path}/whole.wav');
        client.resumeReading();

        while (client.heard.length < head + content.length) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(client.heard.length, head + content.length);
        expect(
          client.heard.substring(client.heard.length - 1000).codeUnits,
          content.sublist(content.length - 1000),
        );
        expect(log, isEmpty);
      });

      test('is cut when its file does not have it', () async {
        make(1000);
        requests.pieces[0] = RemadePiece(
          path: file.path,
          start: 500,
          bytes: 1000,
        );
        await expectLater(ask('$_remade/0'), throwsA(isA<HttpException>()));

        file.deleteSync();
        await expectLater(ask('$_remade/0'), throwsA(isA<HttpException>()));

        expect(log, hasLength(2));
        expect(log.join(), isNot(contains(folder.path)));
      });

      test('does not come to a device forgotten meanwhile', () async {
        make(1000);
        requests.onPiece = () => requests.isPaired = false;

        expect(await ask('$_remade/0'), refuses(RouteReason.unknownDevice));
      });

      test('does not come when a take began meanwhile', () async {
        make(1000);
        requests.onPiece = () => requests.pauseDownloads(paused: true);

        expect(await ask('$_remade/0'), refuses(RouteReason.takeRunning));
      });

      test('is cut when a take begins', () async {
        make(32 * _megabyte);
        final piece = await stall('$_remade/0');

        requests.pauseDownloads(paused: true);

        await expectCutShort(piece, content.length);
        expect(log, isEmpty);
      });

      test('ends the one before of the same device', () async {
        make(32 * _megabyte);
        requests.pieces[1] = RemadePiece(path: file.path, start: 0, bytes: 100);
        final older = await stall('$_remade/0');

        expect((await ask('$_remade/1')).body, content.sublist(0, 100));

        await expectCutShort(older, content.length);
      });

      test('neither ends a download of that device nor is ended '
          'by one', () async {
        make(2 * _megabyte);
        addTake(2 * _megabyte);

        for (final paths in [
          ['$_remade/0', '/takes/t1/files/a.wav'],
          ['/takes/t1/files/a.wav', '$_remade/0'],
        ]) {
          final first = ask(paths.first);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          final both = await [first, ask(paths.last)].wait;

          for (final answer in both) {
            expect(answer.status, HttpStatus.ok);
            expect(answer.body, hasLength(2 * _megabyte));
          }
        }
      });

      test('shares its speed with the downloads', () async {
        make(2 * _megabyte);
        addTake(2 * _megabyte);
        final clock = Stopwatch()..start();

        await [ask('$_remade/0'), ask('/takes/t1/files/a.wav')].wait;

        // The first chunk leaves at once.
        const bytes = 4 * _megabyte - 64 * 1024;
        expect(
          clock.elapsedMicroseconds / Duration.microsecondsPerSecond,
          greaterThan(bytes / kDownloadBytesPerSecond),
        );
      });

      test('ends with the download when the console says so', () async {
        make(32 * _megabyte);
        addTake(32 * _megabyte);
        final piece = await stall('$_remade/0');
        final download = await stall('/takes/t1/files/a.wav');

        server.endDownload('tablet');

        await expectCutShort(piece, content.length);
        await expectCutShort(download, content.length);
      });
    });
  });

  group(RemadePiece, () {
    test('is another one for another place', () {
      const piece = RemadePiece(path: 'a', start: 0, bytes: 8);

      expect(piece, isNot(const RemadePiece(path: 'a', start: 8, bytes: 8)));
    });
  });
}
