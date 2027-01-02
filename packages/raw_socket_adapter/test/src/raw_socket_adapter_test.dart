import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pairing_crypto/pairing_crypto.dart';
import 'package:raw_socket_adapter/raw_socket_adapter.dart';
import 'package:test/test.dart';

/// What a server with a certificate of its own shows.
SecurityContext _newContext() {
  final certificate = ConsoleCertificate.generate();
  return SecurityContext()
    ..useCertificateChainBytes(utf8.encode(certificate.pem))
    ..usePrivateKeyBytes(utf8.encode(certificate.privateKeyPem));
}

void main() {
  final serverContext = _newContext();

  for (final (kind, isEncrypted) in [('a plain', false), ('a TLS', true)]) {
    group('$RawSocketAdapter over $kind connection', () {
      late RawServerSocket server;
      late RawSocket accepted;
      late Socket device;
      late RawSocketAdapter socket;

      setUp(() async {
        server = await RawServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final arriving = server.first;
        final connecting = isEncrypted
            ? SecureSocket.connect(
                server.address,
                server.port,
                onBadCertificate: (_) => true,
              )
            : Socket.connect(server.address, server.port);
        accepted = await arriving;
        socket = isEncrypted
            ? RawSocketAdapter(
                await RawSecureSocket.secureServer(accepted, serverContext),
                under: accepted,
              )
            : RawSocketAdapter(accepted);
        device = await connecting;
        device.done.ignore();
        socket.done.ignore();
      });

      tearDown(() {
        device.destroy();
        socket.destroy();
      });

      /// [count] chunks of 64 KB, each with its number in every byte.
      Stream<List<int>> chunks(
        int count, {
        void Function(int number)? onChunk,
      }) =>
          Stream.fromIterable([for (var i = 0; i < count; i++) i])
              .map((number) {
                onChunk?.call(number);
                return Uint8List(64 * 1024)..fillRange(0, 64 * 1024, number);
              });

      /// Waits until [count] stands still. The system itself keeps a few of the
      /// 62 MB for a connection whose other side takes nothing.
      Future<void> settled(int Function() count) async {
        var before = -1;
        while (count() != before) {
          before = count();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }

      test('says where it leads, and passes on an option', () {
        expect((socket.address, socket.port), (server.address, server.port));
        expect(
          (socket.remoteAddress, socket.remotePort),
          (device.address, device.port),
        );
        expect(socket.setOption(SocketOption.tcpNoDelay, true), isTrue);
      });

      test(
        'passes on what the device says, and that it has finished',
        () async {
          device.add([1, 2, 3]);
          await device.close();

          expect(await socket.expand((chunk) => chunk).toList(), [1, 2, 3]);
        },
      );

      test('leaves what the device says to wait while it is paused', () async {
        var heard = 0;
        var taken = 0;
        final hearing = socket.listen((chunk) => heard += chunk.length)
          ..pause();
        const count = 1000;
        final sending = device.addStream(
          chunks(count, onChunk: (_) => taken++),
        );
        await settled(() => taken);
        expect(heard, 0);
        expect(taken, lessThan(count ~/ 4));

        hearing.resume();
        await sending;
        await device.close();
        await hearing.asFuture<void>();
        expect(heard, count * 64 * 1024);
        await hearing.cancel();
      });

      test('sends all of it, in order', () async {
        final heard = device.expand((chunk) => chunk).toList();
        socket.add([255]);
        await socket.flush();
        await socket.addStream(chunks(100));
        await socket.close();

        expect(await heard, [
          255,
          for (var i = 0; i < 100; i++) ...List.filled(64 * 1024, i),
        ]);
      });

      test('takes no more than a slow device has room for', () async {
        var taken = 0;
        final hearing = device.listen((_) {})..pause();
        const count = 1000;
        final sending = socket.addStream(
          chunks(count, onChunk: (_) => taken++),
        );
        await settled(() => taken);
        expect(taken, lessThan(count ~/ 4));

        hearing.resume();
        await sending;
        expect(taken, count);
        await hearing.cancel();
      });

      test('lets go of what it sends when it is cut', () async {
        final isLetGo = Completer<void>();
        final source = StreamController<List<int>>(onCancel: isLetGo.complete)
          ..add([1]);
        final sending = socket.addStream(source.stream);
        final hearing = StreamIterator(device);
        expect(await hearing.moveNext(), isTrue);
        final clock = Stopwatch()..start();
        socket.destroy();

        await sending;
        await isLetGo.future;
        // An encrypted connection closes when its last bytes are encrypted,
        // which is not at once, and the device hears of it then.
        expect(await hearing.moveNext(), isFalse);
        // It did not need the limit for a device that takes nothing.
        expect(clock.elapsed, lessThan(const Duration(seconds: 10)));
        expect(() => socket.remoteAddress, throwsA(isA<SocketException>()));
        // Whoever still sends must not wait for ever.
        await socket.addStream(chunks(1));
      });

      test('cuts the device when what it sends breaks half way', () async {
        final ended = device.drain<void>();
        final source = StreamController<List<int>>()
          ..add([1])
          ..addError(const FileSystemException('gone'));

        await expectLater(
          socket.addStream(source.stream),
          throwsA(isA<FileSystemException>()),
        );
        await ended;
      });

      test('ends when the device resets the connection', () async {
        Future<Object?> errorOf(Future<void> future) =>
            future.then((_) => null, onError: (Object error) => error);
        final errors = [
          errorOf(socket.drain<void>()),
          errorOf(socket.addStream(StreamController<List<int>>().stream)),
        ].wait;
        device
          ..setRawOption(
            RawSocketOption(
              Platform.isMacOS ? 0xffff : 1,
              Platform.isMacOS ? 0x80 : 13,
              Int32List.fromList([1, 0]).buffer.asUint8List(),
            ),
          )
          ..destroy();

        final reset = isA<SocketException>();
        // An encrypted connection can say that it just ended.
        final expected = isEncrypted ? anyOf(isNull, reset) : reset;
        expect(await errors, everyElement(expected));
      }, testOn: 'mac-os || linux');

      test('lets a device that is slow have the last of it', () async {
        const count = 100;
        final heard = <int>[];
        final hearing = device.listen(heard.addAll)..pause();
        final sending = socket.addStream(chunks(count));
        Timer(const Duration(milliseconds: 200), hearing.resume);
        await sending;
        await socket.flush();
        socket.destroy();

        await hearing.asFuture<void>();
        expect(heard, hasLength(count * 64 * 1024));
        await hearing.cancel();
      });

      test('lets go of a device that takes nothing any more', () async {
        final hearing = device.listen((_) {})..pause();
        socket.addStream(chunks(1000)).ignore();
        await Future<void>.delayed(const Duration(milliseconds: 500));
        Duration? limit;
        runZoned(
          socket.destroy,
          zoneSpecification: ZoneSpecification(
            // The limit passes sooner than it says.
            createTimer: (_, parent, zone, duration, callback) {
              if (duration > Duration.zero) limit = duration;
              return parent.createTimer(zone, duration ~/ 100, callback);
            },
          ),
        );
        expect(limit, const Duration(seconds: 10));

        bool isOpen() {
          try {
            accepted.remoteAddress;
            return true;
          } on SocketException {
            return false;
          }
        }

        while (isOpen()) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        await hearing.cancel();
      });

      test('fails aloud when more of a socket is used than it has', () {
        expect(() => socket.write('x'), throwsNoSuchMethodError);
      });
    });
  }
}
