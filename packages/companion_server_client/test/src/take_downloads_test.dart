import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_server_client/companion_server_client.dart';
import 'package:companion_server_client/src/take_downloads.dart';
import 'package:test/test.dart';

import '../helpers/helpers.dart';

/// A file that opens as [_handle].
class _FakeFile implements File {
  new(this.path, this._handle);

  @override
  final String path;
  final RandomAccessFile _handle;

  @override
  Directory get parent => Directory(path).parent;

  @override
  Future<RandomAccessFile> open({FileMode mode = .read}) async => _handle;

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Gives one chunk, and then an error once [breaks] is done.
class _BreakingHandle implements RandomAccessFile {
  new(this._length);

  final int _length;
  final Completer<void> isRead = Completer();
  final Completer<void> breaks = Completer();
  final Completer<void> isClosed = Completer();
  bool _isStarted = false;

  @override
  Future<int> length() async => _length;

  @override
  Future<RandomAccessFile> setPosition(int position) async => this;

  @override
  Future<Uint8List> read(int count) async {
    if (!_isStarted) {
      _isStarted = true;
      return Uint8List(count);
    }
    isRead.complete();
    await breaks.future;
    throw const FileSystemException('The disk is gone');
  }

  @override
  Future<void> close() async => isClosed.complete();

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Counts the bytes that it gives.
class _CountingHandle implements RandomAccessFile {
  new(this._length);

  final int _length;
  int given = 0;

  @override
  Future<int> length() async => _length;

  @override
  Future<RandomAccessFile> setPosition(int position) async => this;

  @override
  Future<Uint8List> read(int count) async {
    given += count;
    return Uint8List(count);
  }

  @override
  Future<void> close() async {}

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group(TakeDownloads, () {
    const name = 'stems/wet/track_1.wav';
    const etag = '"v1"';
    late Directory folder;
    late FakeRequests requests;
    late List<String> log;
    late CompanionServer server;
    late HttpClient http;

    setUp(() async {
      folder = Directory.systemTemp.createTempSync('take');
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

    /// Puts [count] bytes in a file of the take `t1`.
    Uint8List serve(int count, {String name = name, int? listedAs}) {
      final random = Random(1);
      final bytes = Uint8List.fromList(
        List.generate(count, (_) => random.nextInt(256)),
      );
      final file = File('${folder.path}/$name')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      requests.takes['t1'] = ServedTake(
        sampleRate: 48000,
        files: [
          ServedFile(
            name: name,
            path: file.path,
            bytes: listedAs ?? count,
            etag: etag,
          ),
        ],
      );
      return bytes;
    }

    Future<HttpClientResponse> get({
      String path = '/takes/t1/files/$name',
      String token = FakeRequests.token,
      Map<String, String> headers = const {},
    }) async {
      final request = await http.get('127.0.0.1', server.port, path);
      request.headers.set('authorization', 'Bearer $token');
      headers.forEach(request.headers.set);
      return await request.close();
    }

    Future<List<int>> bodyOf(HttpClientResponse response) =>
        response.expand((bytes) => bytes).toList();

    /// Starts a download that takes nothing after its first bytes.
    Future<RawClient> stall({String token = FakeRequests.token}) async {
      final client = await RawClient.connect(server.port);
      client.say(
        'GET /takes/t1/files/$name HTTP/1.1\r\n'
        'Authorization: Bearer $token\r\n'
        '\r\n',
      );
      while (client.heard.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      client.stopReading();
      return client;
    }

    /// Whether the server gave the file of [client] up: its socket ends short
    /// of [count] bytes.
    Future<void> expectCutShort(RawClient client, int count) async {
      client.resumeReading();
      await client.ended;
      expect(client.heard.length, lessThan(count));
    }

    test('sends the file, and what a device needs to resume it', () async {
      final bytes = serve(200000);

      final response = await get();

      expect(response.statusCode, HttpStatus.ok);
      expect(response.contentLength, bytes.length);
      expect(response.headers.value('accept-ranges'), 'bytes');
      expect(response.headers.value('etag'), etag);
      expect(response.headers.value('content-encoding'), isNull);
      expect(await bodyOf(response), bytes);
    });

    test('sends an empty file', () async {
      serve(0);

      final response = await get();

      expect(response.statusCode, HttpStatus.ok);
      expect(await bodyOf(response), isEmpty);
    });

    test('goes on from where a download ended', () async {
      final bytes = serve(200000);

      final response = await get(
        headers: {'range': 'bytes=150000-', 'if-range': etag},
      );

      expect(response.statusCode, HttpStatus.partialContent);
      expect(
        response.headers.value('content-range'),
        'bytes 150000-199999/200000',
      );
      expect(response.contentLength, 50000);
      expect(await bodyOf(response), bytes.sublist(150000));
    });

    test('starts again when the file is another one by now', () async {
      final bytes = serve(1000);

      final response = await get(
        headers: {'range': 'bytes=500-', 'if-range': '"v0"'},
      );

      expect(response.statusCode, HttpStatus.ok);
      expect(await bodyOf(response), bytes);
    });

    test('says how long the file is when there is no more of it', () async {
      serve(1000);

      final response = await get(headers: {'range': 'bytes=1000-'});

      expect(response.statusCode, HttpStatus.requestedRangeNotSatisfiable);
      expect(response.headers.value('content-range'), 'bytes */1000');
      expect(await bodyOf(response), isEmpty);
    });

    test('finds a name whose slashes are escaped', () async {
      final bytes = serve(10);

      final response = await get(
        path: '/takes/t1/files/${Uri.encodeComponent(name)}',
      );

      expect(await bodyOf(response), bytes);
    });

    test('knows only the names on the list', () async {
      serve(10);
      File('${folder.path}/secret.txt').writeAsStringSync('secret');

      for (final path in [
        '/takes/t1/files/secret.txt',
        '/takes/t1/files/stems/wet/../../secret.txt',
        '/takes/t1/files/stems/wet/%2e%2e/%2e%2e/secret.txt',
        '/takes/t1/files/..%2f..%2f..%2fetc%2fpasswd',
        '/takes/t1/files/%2Fetc%2Fpasswd',
        '/takes/t1/files//etc/passwd',
        '/takes/t1/files/${Uri.encodeComponent('${folder.path}/$name')}',
        '/takes/t1/files/$name%00',
        '/takes/t1/files/',
        '/takes/../t1/files/$name',
        '/takes/nobody/files/$name',
      ]) {
        // Written by hand: `HttpClient` would tidy the path first.
        final client = await RawClient.connect(server.port);
        client.say(
          'GET $path HTTP/1.1\r\n'
          'Authorization: Bearer ${FakeRequests.token}\r\n'
          'Connection: close\r\n'
          '\r\n',
        );
        await client.ended;
        expect(client.heard, startsWith('HTTP/1.1 404 '), reason: path);
        expect(client.heard, endsWith('{"reason":"notFound"}'), reason: path);
      }
    });

    test('follows no link out of the take', () async {
      serve(10);
      final outside = Directory.systemTemp.createTempSync('outside');
      addTearDown(() => outside.deleteSync(recursive: true));
      File('${outside.path}/track_1.wav').writeAsStringSync('0123456789');

      // The file itself.
      final file = File('${folder.path}/$name')..deleteSync();
      Link(file.path).createSync('${outside.path}/track_1.wav');
      expect((await get()).statusCode, HttpStatus.notFound);

      // The folder it is in.
      file.parent.deleteSync(recursive: true);
      Link(file.parent.path).createSync(outside.path);
      expect(file.existsSync(), isTrue);
      expect((await get()).statusCode, HttpStatus.notFound);

      // Neither a folder nor a file that is gone is one to send.
      Link(file.parent.path).deleteSync();
      expect((await get()).statusCode, HttpStatus.notFound);
      Directory(file.path).createSync(recursive: true);
      expect((await get()).statusCode, HttpStatus.notFound);
    });

    test('never sends a file as another one than the list says', () async {
      for (final listedAs in [999, 1001]) {
        serve(1000, listedAs: listedAs);

        await expectLater(get().then(bodyOf), throwsA(isA<HttpException>()));
      }
      expect(log, hasLength(2));
      expect(log.join(), isNot(contains(folder.path)));
    });

    test('sends no faster than it may, whoever asks', () async {
      const count = 2 * 1024 * 1024;
      serve(count);
      final clock = Stopwatch()..start();

      await [
        get().then(bodyOf),
        get(token: FakeRequests.phoneToken).then(bodyOf),
      ].wait;

      // The first chunk leaves at once.
      const bytes = 2 * count - 64 * 1024;
      expect(
        clock.elapsedMicroseconds / Duration.microsecondsPerSecond,
        greaterThan(bytes / kDownloadBytesPerSecond),
      );
    });

    group('keeps to itself that a file breaks', () {
      late _BreakingHandle handle;
      late RawClient client;

      setUp(() async {
        const count = 1024 * 1024;
        serve(count);
        handle = _BreakingHandle(count);
        await server.close();
        server = await IOOverrides.runZoned(
          () => openServer(requests, log: log.add),
          createFile: (path) => _FakeFile(path, handle),
        );
        client = (await stall())..resumeReading();
        await handle.isRead.future;
      });

      /// Breaks the file, and lets an error that nobody caught end the test.
      Future<void> breakIt() async {
        handle.breaks.complete();
        await handle.isClosed.future;
        await pumpEventQueue();
      }

      test('when the device waits for it', () async {
        await breakIt();
        await client.ended;
        expect(log, hasLength(1));
      });

      test('when the device is gone', () async {
        client.socket.destroy();
        // Until the server sees it.
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await breakIt();
        // None when the connection was reset: the download has ended by then.
        expect(log.length, lessThanOrEqualTo(1));
      });

      test('when a take has stopped the download', () async {
        requests.pauseDownloads(paused: true);
        await client.ended;
        await breakIt();
        expect(log, isEmpty);
      });
    });

    group('while downloads are paused', () {
      test('refuses, and says when to try again', () async {
        final bytes = serve(1000);
        requests.pauseDownloads(paused: true);

        final refused = await get();
        expect(refused.statusCode, HttpStatus.serviceUnavailable);
        expect(refused.headers.value('retry-after'), '5');
        expect(
          String.fromCharCodes(await bodyOf(refused)),
          '{"reason":"${RouteReason.takeRunning.name}"}',
        );

        requests.pauseDownloads(paused: false);
        expect(await bodyOf(await get()), bytes);
      });

      test('knows it from the start', () async {
        serve(1000);
        requests.pauseDownloads(paused: true);
        await server.close();
        server = await openServer(requests);

        expect((await get()).statusCode, HttpStatus.serviceUnavailable);
      });

      test('has stopped the one that ran, within a chunk', () async {
        const count = 16 * 1024 * 1024;
        serve(count);
        final handle = _CountingHandle(count);
        await server.close();
        server = await IOOverrides.runZoned(
          () => openServer(requests, log: log.add),
          createFile: (path) => _FakeFile(path, handle),
        );
        final response = await get();
        var there = 0;
        int? givenAtPause;
        Object? error;
        try {
          await for (final chunk in response) {
            there += chunk.length;
            if (givenAtPause == null && there > 1024 * 1024) {
              givenAtPause = handle.given;
              requests.pauseDownloads(paused: true);
            }
          }
        } on HttpException catch (e) {
          error = e;
        }

        expect(error, isNotNull);
        // The device can get more: what was on its way comes too.
        expect(handle.given - givenAtPause!, lessThanOrEqualTo(64 * 1024));
        // Nobody did anything wrong.
        expect(log, isEmpty);
      });

      test('has dropped the one that hung', () async {
        const count = 32 * 1024 * 1024;
        serve(count);
        final stalled = await stall();

        requests.pauseDownloads(paused: true);

        await expectCutShort(stalled, count);
      });
    });

    group('gives a device one download', () {
      test('and the newest wins over one that hangs', () async {
        const count = 32 * 1024 * 1024;
        final bytes = serve(count);
        final stalled = await stall();

        final resumed = await get(
          headers: {'range': 'bytes=${count - 100000}-', 'if-range': etag},
        );

        expect(await bodyOf(resumed), bytes.sublist(count - 100000));
        await expectCutShort(stalled, count);
      });

      test("and leaves another device's alone", () async {
        final bytes = serve(3 * 1024 * 1024);

        final both = await [
          get().then(bodyOf),
          get(token: FakeRequests.phoneToken).then(bodyOf),
        ].wait;

        expect(both, everyElement(bytes));
      });

      test('and gives up one that takes nothing for 10 s', () async {
        const count = 32 * 1024 * 1024;
        serve(count);
        final stalled = await stall();

        await Future<void>.delayed(const Duration(seconds: 11));

        await expectCutShort(stalled, count);
      });
    });

    test('ends when the console says so, for that device', () async {
      const count = 32 * 1024 * 1024;
      final bytes = serve(count);
      final stalled = await stall();
      final other = get(token: FakeRequests.phoneToken).then(bodyOf);

      server.endDownload('tablet');

      await expectCutShort(stalled, count);
      expect(await other, bytes);
    });

    test('does not start for a device forgotten meanwhile', () async {
      serve(1000);
      requests.onFiles = () => requests.isPaired = false;

      final response = await get();

      expect(response.statusCode, HttpStatus.unauthorized);
    });

    test('ends with the server', () async {
      const count = 32 * 1024 * 1024;
      serve(count);
      final stalled = await stall();

      await server.close();

      await expectCutShort(stalled, count);
    });
  });
}
