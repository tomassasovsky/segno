import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:pairing_crypto/pairing_crypto.dart';
import 'package:test/test.dart';

const _token = 'secret-token';
const _accepted = PairAccepted(
  consoleName: 'Segno',
  deviceId: '2',
  token: _token,
);
final _certificate = ConsoleCertificate.generate();
final String _id = consoleIdOf(_certificate.der);

/// What a console with [certificate] shows, and [others] beside it.
SecurityContext _contextOf(
  ConsoleCertificate certificate, {
  String others = '',
}) => SecurityContext()
  ..useCertificateChainBytes(utf8.encode('${certificate.pem}$others'))
  ..usePrivateKeyBytes(utf8.encode(certificate.privateKeyPem));
const _hello = ClientHello(app: '0.1.0', language: 'en');
const _file = TakeFileInfo(name: 'stems/a b.wav', bytes: 8, etag: '"1"');

void main() {
  group(SocketConsoleLinkClient, () {
    late HttpServer server;
    late ConsoleAddress address;
    late ConsoleAccess access;
    late SocketConsoleLinkClient client;
    late List<HttpRequest> requests;
    late FutureOr<void> Function(HttpRequest request) answer;

    setUp(() async {
      requests = [];
      Future<void> hear(HttpRequest request) async {
        requests.add(request);
        await answer(request);
      }

      server =
          await HttpServer.bindSecure(
              InternetAddress.loopbackIPv4,
              0,
              _contextOf(_certificate),
            )
            ..listen(hear);
      address = ConsoleAddress(server.address.address, server.port);
      access = ConsoleAccess(address: address, consoleId: _id, token: _token);
      client = SocketConsoleLinkClient();
    });

    tearDown(() => server.close(force: true));

    /// The console answers with [status] and [body].
    void reply(List<int> body, {int status = HttpStatus.ok}) {
      answer = (request) async {
        request.response
          ..statusCode = status
          ..add(body);
        await request.response.close();
      };
    }

    void replyJson(Object json, {int status = HttpStatus.ok}) =>
        reply(utf8.encode(jsonEncode(json)), status: status);

    Future<FromConsole<PairAccepted>> pair() => client.pair(
      address,
      code: '123456',
      deviceName: 'Phone',
      installId: 'install-1',
    );

    group('the routes', () {
      test('ask who is there without a token', () async {
        const there = HelloReply(consoleName: 'Segno', pairing: true);
        replyJson(there.toJson());

        expect(await client.hello(address), (consoleId: _id, reply: there));
        expect(requests.single.uri.path, '/hello');
        expect(
          requests.single.headers.value(HttpHeaders.authorizationHeader),
          isNull,
        );
      });

      test('pair with the code, and never send it', () async {
        final console = _PairingConsole('123456');
        answer = console.answer;

        expect(await pair(), (consoleId: _id, reply: _accepted));
        expect(
          [for (final request in requests) (request.method, request.uri.path)],
          [('POST', '/pair/start'), ('POST', '/pair/finish')],
        );
        expect(console.finishes.single.deviceName, 'Phone');
        expect(console.finishes.single.installId, 'install-1');
        expect(console.heard.join(), isNot(contains('123456')));
      });

      test('pair with no other code', () async {
        final console = _PairingConsole('654321');
        answer = console.answer;

        await expectLater(pair(), throwsA(isA<WrongCode>()));
      });

      test('pair with nobody who cannot prove that they have the '
          'code', () async {
        final console = _PairingConsole('654321')..isHonest = false;
        answer = console.answer;

        await expectLater(pair(), throwsA(isA<WrongCode>()));
        expect(console.finishes, hasLength(1));
      });

      test('pair when the answer is lost on its way', () async {
        final console = _PairingConsole('123456')..lost = 2;
        answer = console.answer;

        expect(await pair(), (consoleId: _id, reply: _accepted));
        expect(console.finishes, hasLength(3));
        expect(console.finishes.toSet(), hasLength(1));
      });

      test('give up a pairing whose answers are all lost', () async {
        final console = _PairingConsole('123456')..lost = 9;
        answer = console.answer;

        await expectLater(pair(), throwsA(isA<NoConsole>()));
        expect(console.finishes, hasLength(3));
      });

      test('take no message that is not one of an exchange', () async {
        replyJson(PairStarted(exchangeId: '1', message: Uint8List(3)).toJson());

        await expectLater(pair(), throwsA(isA<BadReply>()));
      });

      test('give the files and the picture of a take', () async {
        const files = TakeFilesReply(files: [_file], sampleRate: 48000);
        replyJson(files.toJson());
        expect(await client.takeFiles(access, 'take 1'), files);

        final peaks = Uint8List(kPeakCount)..[3] = 200;
        reply(peaks);
        expect(await client.takePeaks(access, 'take 1'), peaks);

        expect(
          [for (final request in requests) request.uri.pathSegments],
          [
            ['takes', 'take 1', 'files'],
            ['takes', 'take 1', 'peaks'],
          ],
        );
        for (final request in requests) {
          expect(
            request.headers.value(HttpHeaders.authorizationHeader),
            'Bearer $_token',
          );
        }
      });

      test('say why the console refuses', () async {
        final refusals = <LinkException>[];
        for (final reason in RouteReason.values) {
          replyJson(RouteRefusal(reason).toJson(), status: reason.status);
          try {
            await pair();
          } on LinkException catch (refusal) {
            refusals.add(refusal);
          }
        }

        expect(refusals, [
          isA<PairingClosed>(),
          isA<WrongCode>(),
          isA<SlowDown>(),
          isA<BadReply>(),
          isA<UnknownDevice>(),
          isA<TooManyDevices>(),
          isA<NotFound>(),
          isA<TakeRunning>(),
          isA<StillPlaying>(),
        ]);
      });

      test('take nothing that is not the protocol', () async {
        for (final body in [
          utf8.encode('<html>'),
          utf8.encode('{"consoleName": 1}'),
          const [0xff, 0xfe],
          Uint8List(kMaxServerFrameBytes + 1),
        ]) {
          reply(body);
          await expectLater(client.hello(address), throwsA(isA<BadReply>()));
        }
        reply(utf8.encode('Bad gateway'), status: HttpStatus.badGateway);
        await expectLater(client.hello(address), throwsA(isA<BadReply>()));
        reply(Uint8List(kPeakCount - 1));
        await expectLater(
          client.takePeaks(access, 'take-1'),
          throwsA(isA<BadReply>()),
        );
      });

      test('do not take the token to another address', () async {
        answer = (request) => request.response.redirect(Uri(path: '/other'));

        await expectLater(
          client.takeFiles(access, 'take-1'),
          throwsA(isA<BadReply>()),
        );
        expect(requests, hasLength(1));
      });
    });

    test('finds $NoConsole where nothing listens and where nothing '
        'can', () async {
      await server.close(force: true);

      for (final address in [
        address,
        const ConsoleAddress('', kCompanionPort),
        const ConsoleAddress('segno:80', kCompanionPort),
        const ConsoleAddress('127.0.0.1', 0),
        const ConsoleAddress('127.0.0.1', 70000),
      ]) {
        final access = ConsoleAccess(
          address: address,
          consoleId: _id,
          token: _token,
        );
        for (final call in [
          () => client.hello(address),
          () => client.open(access, hello: _hello),
          () => client.takePeaks(access, 'take-1'),
          () => client
              .download(access, takeId: '1', file: _file, to: '/tmp/none')
              .last,
        ]) {
          await expectLater(call(), throwsA(isA<NoConsole>()));
        }
      }
    });

    group('another console at the address', () {
      late ConsoleCertificate other;

      setUp(() => other = ConsoleCertificate.generate());

      /// Every call that carries the token to [address].
      List<Future<Object?> Function()> callsWith(ConsoleAccess access) => [
        () => client.open(access, hello: _hello),
        () => client.takeFiles(access, 'take-1'),
        () => client.takePeaks(access, 'take-1'),
        () => client
            .download(access, takeId: '1', file: _file, to: '/tmp/none')
            .last,
        () => client.takePedals(access, 'take-1', language: 'en'),
        () => client.setTakePedals(
          access,
          'take-1',
          track: 'track:0',
          ask: const PedalsAsk({}),
          language: 'en',
        ),
        () => client.remade(access, 'take-1', track: 'track:0', name: 'a'),
        () => client
            .remadePiece(
              access,
              'take-1',
              track: 'track:0',
              name: 'a',
              piece: 0,
            )
            .last,
      ];

      for (final showsBoth in [false, true]) {
        final and = showsBoth ? ', though it shows the right one too' : '';
        test('is told nothing$and', () async {
          final heard = <int>[];
          final impostor = await SecureServerSocket.bind(
            InternetAddress.loopbackIPv4,
            0,
            _contextOf(other, others: showsBoth ? _certificate.pem : ''),
          );
          addTearDown(impostor.close);
          impostor.listen(
            (socket) => socket.listen(heard.addAll, onError: (_) {}),
            onError: (_) {},
          );
          final access = ConsoleAccess(
            address: ConsoleAddress(impostor.address.address, impostor.port),
            consoleId: _id,
            token: _token,
          );

          for (final call in callsWith(access)) {
            await expectLater(call(), throwsA(isA<NoConsole>()));
          }
          await pumpEventQueue();
          expect(heard, isEmpty);
        });

        test('is known by its own certificate$and', () async {
          final impostor = await HttpServer.bindSecure(
            InternetAddress.loopbackIPv4,
            0,
            _contextOf(other, others: showsBoth ? _certificate.pem : ''),
          );
          addTearDown(() => impostor.close(force: true));
          impostor.listen((request) {
            const reply = HelloReply(consoleName: 'Segno', pairing: true);
            request.response.write(CompanionCodec.encode(reply));
            unawaited(request.response.close());
          });

          final met = await client.hello(
            ConsoleAddress(impostor.address.address, impostor.port),
          );
          expect(met.consoleId, consoleIdOf(other.der));
        });
      }
    });

    test('finds $NoConsole where nobody encrypts, and where the connection '
        'breaks in the handshake', () async {
      for (final end in <void Function(Socket)>[
        (socket) => socket.write('HTTP/1.1 400 Bad Request\r\n\r\n'),
        (socket) => socket.destroy(),
      ]) {
        final other = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(other.close);
        other.listen((socket) {
          socket.done.ignore();
          socket.listen((_) => end(socket), onError: (_) {});
        });

        await expectLater(
          client.hello(ConsoleAddress(other.address.address, other.port)),
          throwsA(isA<NoConsole>()),
        );
      }
    });

    test('leaves no connection open to a console that goes silent in the '
        'handshake', () async {
      final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(silent.close);
      final isEnded = Completer<void>();
      silent.listen((socket) {
        socket.done.ignore();
        socket.listen(
          (_) {},
          onError: (_) {},
          onDone: isEnded.complete,
          cancelOnError: false,
        );
      });

      await expectLater(
        client.hello(ConsoleAddress(silent.address.address, silent.port)),
        throwsA(isA<NoConsole>()),
      );
      await isEnded.future.timeout(const Duration(seconds: 10));
    });

    test('gives up on a console that does not answer', () async {
      final asked = StreamController<HttpRequest>();
      answer = asked.add;

      await Future.wait([
        expectLater(client.hello(address), throwsA(isA<NoConsole>())),
        expectLater(
          client.open(access, hello: _hello),
          throwsA(isA<NoConsole>()),
        ),
      ]);

      // The socket that opens too late is closed again.
      final late = await asked.stream.firstWhere(
        WebSocketTransformer.isUpgradeRequest,
      );
      final socket = await WebSocketTransformer.upgrade(late);
      expect(await socket.isEmpty, isTrue);
    });

    group('the link', () {
      late Completer<WebSocket> console;

      setUp(() {
        console = Completer();
        answer = (request) async =>
            console.complete(await WebSocketTransformer.upgrade(request));
      });

      Future<(ConsoleLink, List<ServerMessage>, WebSocket)> open() async {
        final link = await client.open(access, hello: _hello);
        final heard = <ServerMessage>[];
        link.messages.listen(heard.add);
        return (link, heard, await console.future);
      }

      test('carries messages both ways', () async {
        final (link, heard, console) = await open();
        const reply = ClockReply(t1: 1, t2: 2, t3: 3);
        // A newer console can say things this app does not know.
        console
          ..add('{"t": "news"}')
          ..add(CompanionCodec.encode(reply));
        link.send(const ClockAsk(1));

        final said = await console.take(2).toList();
        while (heard.isEmpty) {
          await pumpEventQueue();
        }

        expect(
          [for (final frame in said) CompanionCodec.decodeClient('$frame')],
          [_hello, const ClockAsk(1)],
        );
        expect(heard, [reply]);
        expect(requests.single.uri.path, '/ws');
        expect(
          requests.single.headers.value(HttpHeaders.authorizationHeader),
          'Bearer $_token',
        );
      });

      test('ends as the console says', () async {
        final (link, heard, console) = await open();
        const bye = ServerBye(ByeReason.wrongVersion, protocol: 9);
        console
          ..add(CompanionCodec.encode(bye))
          ..add(CompanionCodec.encode(const ClockReply(t1: 1, t2: 2, t3: 3)));

        expect(
          await link.done,
          const LinkEnd(reason: ByeReason.wrongVersion, protocol: 9),
        );
        link.send(const ClockAsk(1));
        expect(await console.toList(), [CompanionCodec.encode(_hello)]);
        expect(heard, [bye]);
      });

      test('ends without a reason when the console is gone', () async {
        final (link, _, console) = await open();
        await console.close();

        expect(await link.done, const LinkEnd());
      });

      test('says goodbye when the app closes it', () async {
        final (link, _, console) = await open();
        await link.close();
        await link.close();

        expect(await link.done, const LinkEnd(reason: ByeReason.closing));
        expect(
          CompanionCodec.decodeClient('${await console.last}'),
          const ClientBye(),
        );
      });

      for (final (what, frame) in [
        ('a broken message', '{"t": "welcome"}'),
        ('bytes', const [1, 2]),
      ]) {
        test('leaves a console that sends $what', () async {
          final (link, heard, console) = await open();
          console.add(frame);

          expect(await link.done, const LinkEnd(reason: ByeReason.badMessage));
          expect(
            CompanionCodec.decodeClient('${await console.last}'),
            const ClientBye(ByeReason.badMessage),
          );
          expect(heard, isEmpty);
        });
      }

      test('is not opened for a device that the console refuses', () async {
        for (final (status, refusal) in [
          (HttpStatus.unauthorized, isA<UnknownDevice>()),
          (HttpStatus.tooManyRequests, isA<TooManyDevices>()),
          (HttpStatus.notFound, isA<BadReply>()),
        ]) {
          reply(const [], status: status);
          await expectLater(
            client.open(access, hello: _hello),
            throwsA(refusal),
          );
        }
      });
    });

    group('the pedals of a take', () {
      const board = TakeBoard(
        board: BoardInfo(sound: BoardSound(changed: false), runs: []),
        knobs: KnobsInfo({}),
        sound: RemadeNames(played: 'a1', unmuted: 'a1-unmuted'),
      );
      const ask = PedalsAsk({
        'track:0': [
          TakePedal('ñ', look: 'Amp', values: {0: 0.5}),
        ],
      });

      Stream<List<int>> piece() => client.remadePiece(
        access,
        'take 1',
        track: 'track:0',
        name: 'a1',
        piece: 12,
      );

      test('are asked for as the protocol says', () async {
        const pedals = TakePedalsReply({'track:0': board});
        replyJson(pedals.toJson());
        expect(
          await client.takePedals(access, 'take 1', language: 'es'),
          pedals,
        );

        String? sent;
        answer = (request) async {
          sent = await utf8.decodeStream(request);
          request.response.write(jsonEncode(board.toJson()));
          await request.response.close();
        };
        expect(
          await client.setTakePedals(
            access,
            'take 1',
            track: 'track:0',
            ask: ask,
            language: 'es',
          ),
          board,
        );
        expect(PedalsAsk.fromJson(CompanionCodec.decodeBody(sent!)), ask);

        const remade = RemadeReply(.making, frames: 1, total: 2, sampleRate: 3);
        replyJson(remade.toJson());
        expect(
          await client.remade(access, 'take 1', track: 'track:0', name: 'a1'),
          remade,
        );

        reply(const [1, 2, 3]);
        expect(await piece().expand((bytes) => bytes).toList(), [1, 2, 3]);

        expect(
          [
            for (final HttpRequest(:method, :uri) in requests)
              (method, uri.pathSegments.join('/'), uri.query),
          ],
          [
            ('GET', 'takes/take 1/pedals', 'language=es'),
            ('POST', 'takes/take 1/pedals/track:0', 'language=es'),
            ('GET', 'takes/take 1/remade/track:0/a1', ''),
            ('GET', 'takes/take 1/remade/track:0/a1/12', ''),
          ],
        );
        for (final request in requests) {
          expect(
            request.headers.value(HttpHeaders.authorizationHeader),
            'Bearer $_token',
          );
        }
      });

      test('come without a piece that the console refuses', () async {
        for (final (reason, refusal) in [
          (RouteReason.notFound, isA<NotFound>()),
          (RouteReason.takeRunning, isA<TakeRunning>()),
          (RouteReason.unknownDevice, isA<UnknownDevice>()),
        ]) {
          replyJson(RouteRefusal(reason).toJson(), status: reason.status);
          await expectLater(
            piece(),
            emitsInOrder([emitsError(refusal), emitsDone]),
          );
        }
      });

      test('come without the rest of a piece that is cut', () async {
        answer = (request) async {
          request.response.contentLength = 100;
          final socket = await request.response.detachSocket();
          socket.add(Uint8List(40));
          await socket.flush();
          await socket.close();
        };

        await expectLater(
          piece().map((bytes) => bytes.length),
          emitsInOrder([40, emitsError(isA<NoConsole>()), emitsDone]),
        );
      });

      test('find $NoConsole when it is not there', () async {
        await server.close(force: true);

        await expectLater(
          piece(),
          emitsInOrder([emitsError(isA<NoConsole>()), emitsDone]),
        );
      });

      test(
        'come no more when nobody listens, though the console hangs',
        () async {
          final gone = Completer<void>();
          answer = (request) async {
            request.response.contentLength = 100;
            final socket = await request.response.detachSocket();
            unawaited(socket.drain<void>().whenComplete(gone.complete));
            socket.add(Uint8List(40));
            await socket.flush();
          };
          final came = Completer<void>();
          final hearing = piece().listen((_) => came.complete());
          await came.future;

          final clock = Stopwatch()..start();
          await hearing.cancel();
          await gone.future;

          expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
        },
      );

      test('are not asked for when they are not wanted any more', () async {
        await piece().listen(null).cancel();
        await pumpEventQueue();
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(requests, isEmpty);
      });

      test('wait for a listener that pauses', () async {
        reply(const [1, 2, 3]);
        final heard = <int>[];
        final hearing = piece().listen(heard.addAll)..pause();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(heard, isEmpty);

        hearing.resume();
        while (heard.isEmpty) {
          await pumpEventQueue();
        }
        await hearing.cancel();

        expect(heard, [1, 2, 3]);
      });
    });

    group('a download', () {
      late Directory folder;
      late String to;
      late Uint8List content;
      late String etag;
      late String listed;

      setUp(() async {
        folder = await Directory.systemTemp.createTemp('download');
        to = '${folder.path}/take/a.wav';
        final random = math.Random(1);
        content = Uint8List.fromList([
          for (var i = 0; i < 300000; i++) random.nextInt(256),
        ]);
        etag = listed = '"1"';
      });

      tearDown(() => folder.delete(recursive: true));

      Stream<int> download() => client.download(
        access,
        takeId: 'take-1',
        file: TakeFileInfo(name: _file.name, bytes: 8, etag: listed),
        to: to,
      );

      /// The console sends the file as the protocol says. The link breaks after
      /// [cut] bytes when there is one.
      Future<void> send(HttpRequest request, {int? cut}) async {
        final HttpRequest(:headers, :response) = request;
        final range = headers.value(HttpHeaders.rangeHeader);
        var from = 0;
        if (range != null && headers.value(HttpHeaders.ifRangeHeader) == etag) {
          from = int.parse(range.substring('bytes='.length, range.length - 1));
          if (from >= content.length) {
            response
              ..statusCode = HttpStatus.requestedRangeNotSatisfiable
              ..contentLength = 0;
            await response.close();
            return;
          }
          response
            ..statusCode = HttpStatus.partialContent
            ..headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $from-${content.length - 1}/${content.length}',
            );
        }
        response
          ..headers.set(HttpHeaders.etagHeader, etag)
          ..contentLength = content.length - from;
        final socket = await response.detachSocket();
        socket.add(
          Uint8List.sublistView(
            content,
            from,
            cut == null ? content.length : from + cut,
          ),
        );
        await socket.flush();
        await socket.close();
      }

      List<String?> ranges() => [
        for (final request in requests)
          request.headers.value(HttpHeaders.rangeHeader),
      ];

      int there() => File('$to.part').lengthSync();

      Future<void> expectWhole() async {
        expect(await File(to).readAsBytes(), content);
        // Nothing else is left.
        expect(await File(to).parent.list().length, 1);
      }

      test('that is cut twice ends the same as the file', () async {
        final starts = <String?>[null];
        answer = (request) => send(request, cut: 90000);
        for (var cut = 0; cut < 2; cut++) {
          await expectLater(
            download(),
            emitsThrough(emitsError(isA<NoConsole>())),
          );
          expect(there(), allOf(greaterThan(0), lessThan(content.length)));
          expect(File(to).existsSync(), isFalse);
          starts.add('bytes=${there()}-');
        }
        answer = send;

        final from = there();
        final progress = await download().toList();

        expect(progress.first, from);
        expect(progress.last, content.length);
        expect(ranges(), starts);
        expect(requests.first.uri.pathSegments, [
          'takes',
          'take-1',
          'files',
          'stems',
          'a b.wav',
        ]);
        await expectWhole();
      });

      test('starts again when the file is another one by now', () async {
        answer = (request) => send(request, cut: 90000);
        await expectLater(download().last, throwsA(isA<NoConsole>()));
        content = Uint8List.fromList(content.reversed.toList());
        etag = listed = '"2"';
        await expectLater(download().first, completion(0));
        await expectLater(download().last, throwsA(isA<NoConsole>()));
        answer = send;

        await download().drain<void>();

        expect(ranges().last, isNotNull);
        await expectWhole();
      });

      test('takes no other version than the one that was listed', () async {
        answer = (request) => send(request, cut: 90000);
        await expectLater(download().last, throwsA(isA<NoConsole>()));
        final part = there();
        etag = '"2"';
        answer = send;

        await expectLater(download().toList(), throwsA(isA<FileChanged>()));

        expect(File(to).existsSync(), isFalse);
        expect(there(), part);
      });

      test('starts again when more is here than the file has', () async {
        answer = send;
        await File('$to.part').create(recursive: true);
        await File('$to.part').writeAsBytes(content);
        await File('$to.part.etag').writeAsString(etag);

        await download().drain<void>();

        expect(ranges(), ['bytes=${content.length}-', null]);
        await expectWhole();
      });

      test('starts again when nothing says what a part is of', () async {
        answer = send;
        await File('$to.part').create(recursive: true);
        await File('$to.part').writeAsBytes(const [1, 2, 3]);

        await download().drain<void>();

        await expectWhole();
      });

      test('finds $NoSpace on a full disk', () async {
        answer = (request) async {
          try {
            await send(request);
          } on SocketException {
            // The app hangs up before it has all of the file.
          }
        };
        await Link('$to.part').create('/dev/full', recursive: true);

        await expectLater(download().last, throwsA(isA<NoSpace>()));

        expect(File(to).existsSync(), isFalse);
      }, skip: !File('/dev/full').existsSync());

      test('stops when nobody listens, and keeps what came', () async {
        answer = (request) async {
          request.response
            ..contentLength = content.length
            ..headers.set(HttpHeaders.etagHeader, etag)
            ..add(Uint8List.sublistView(content, 0, 90000));
          await request.response.flush();
        };
        await download().firstWhere((bytes) => bytes > 0);
        expect(there(), greaterThan(0));
        expect(File(to).existsSync(), isFalse);
        answer = send;

        await download().drain<void>();

        expect(ranges().last, startsWith('bytes='));
        await expectWhole();
      });

      test('that is stopped at once asks for nothing', () async {
        answer = send;
        await download().listen(null).cancel();

        expect(requests, isEmpty);
        expect(folder.listSync(), isEmpty);
      });

      test('that is stopped while it connects asks for nothing', () async {
        answer = send;
        final slow = await RawServerSocket.bind(server.address, 0);
        addTearDown(slow.close);
        final asking = client
            .download(
              ConsoleAccess(
                address: ConsoleAddress(slow.address.address, slow.port),
                consoleId: _id,
                token: _token,
              ),
              takeId: 'take-1',
              file: _file,
              to: to,
            )
            .listen(null);
        final accepted = await slow.first;

        final cancelled = asking.cancel();
        final console = await RawSecureSocket.secureServer(
          accepted,
          _contextOf(_certificate),
        );
        await cancelled;

        final heard = console
            .handleError((_) {})
            .takeWhile((event) => event != RawSocketEvent.readClosed);
        expect(await heard.contains(RawSocketEvent.read), isFalse);
        expect(folder.listSync(), isEmpty);
      });

      test('says why the console does not send the file', () async {
        replyJson(
          const RouteRefusal(RouteReason.takeRunning).toJson(),
          status: RouteReason.takeRunning.status,
        );

        await expectLater(download().last, throwsA(isA<TakeRunning>()));
      });

      test('takes no answer that does not fit what it asked', () async {
        await File('$to.part').create(recursive: true);
        await File('$to.part').writeAsBytes(const [1, 2, 3]);
        await File('$to.part.etag').writeAsString(etag);

        for (final range in ['bytes 5-9/10', 'bytes 5-/10', null]) {
          answer = (request) async {
            request.response.statusCode = HttpStatus.partialContent;
            if (range != null) {
              request.response.headers.set(
                HttpHeaders.contentRangeHeader,
                range,
              );
            }
            await request.response.close();
          };
          await expectLater(download().last, throwsA(isA<BadReply>()));
        }

        expect(await File('$to.part').readAsBytes(), [1, 2, 3]);
      });
    });
  });
}

/// A console's side of a pairing, which shows [_code].
class _PairingConsole {
  new(this._code);

  final String _code;
  late PairingProofs _proofs;

  /// Whether it gives a token only to an app that has the code.
  bool isHonest = true;

  /// How many of the next answers to the app's proof are lost.
  int lost = 0;

  /// Every body it got, and the ones that end a pairing.
  final List<String> heard = [];
  final List<PairFinishAsk> finishes = [];

  Future<void> answer(HttpRequest request) async {
    final body = await utf8.decodeStream(request);
    heard.add(body);
    final json = CompanionCodec.decodeBody(body);
    final response = request.response;
    if (request.uri.path == '/pair/start') {
      final exchange = PairingExchange(
        .console,
        code: _code,
        certificateDer: _certificate.der,
      );
      _proofs = exchange.finish(PairStartAsk.fromJson(json).message);
      response.write(
        CompanionCodec.encode(
          PairStarted(exchangeId: 'exchange-1', message: exchange.message),
        ),
      );
    } else {
      final ask = PairFinishAsk.fromJson(json);
      finishes.add(ask);
      if (lost > 0) {
        lost--;
        return (await response.detachSocket(writeHeaders: false)).destroy();
      }
      if (isHonest && !_proofs.isTheirs(ask.proof)) {
        response
          ..statusCode = RouteReason.wrongCode.status
          ..write(
            CompanionCodec.encode(const RouteRefusal(RouteReason.wrongCode)),
          );
      } else {
        response.write(
          CompanionCodec.encode(
            PairFinished(proof: _proofs.mine, accepted: _accepted),
          ),
        );
      }
    }
    await response.close();
  }
}
