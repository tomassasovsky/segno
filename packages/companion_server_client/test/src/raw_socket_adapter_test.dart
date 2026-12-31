import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:companion_server_client/src/raw_socket_adapter.dart';
import 'package:test/test.dart';

void main() {
  group(RawSocketAdapter, () {
    late RawServerSocket server;
    late Socket device;
    late RawSocketAdapter socket;

    setUp(() async {
      server = await RawServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final arriving = server.first;
      device = await Socket.connect(server.address, server.port);
      device.done.ignore();
      socket = RawSocketAdapter(await arriving);
      socket.done.ignore();
    });

    tearDown(() {
      device.destroy();
      socket.destroy();
    });

    /// [count] chunks of 64 KB, each with its number in every byte.
    Stream<List<int>> chunks(int count, {void Function(int number)? onChunk}) =>
        Stream.fromIterable([for (var i = 0; i < count; i++) i]).map((number) {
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

    test('passes on what the device says, and that it has finished', () async {
      device.add([1, 2, 3]);
      await device.close();

      expect(await socket.expand((chunk) => chunk).toList(), [1, 2, 3]);
    });

    test('leaves what the device says to wait while it is paused', () async {
      var heard = 0;
      var taken = 0;
      final hearing = socket.listen((chunk) => heard += chunk.length)..pause();
      const count = 1000;
      final sending = device.addStream(chunks(count, onChunk: (_) => taken++));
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
      final sending = socket.addStream(chunks(count, onChunk: (_) => taken++));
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
      await device.first;
      socket.destroy();

      await sending;
      await isLetGo.future;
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

    test('ends with an error when the device resets the connection', () async {
      final heard = expectLater(socket, emitsError(isA<SocketException>()));
      final sending = expectLater(
        socket.addStream(StreamController<List<int>>().stream),
        throwsA(isA<SocketException>()),
      );
      device
        ..setRawOption(
          RawSocketOption(
            Platform.isMacOS ? 0xffff : 1,
            Platform.isMacOS ? 0x80 : 13,
            Int32List.fromList([1, 0]).buffer.asUint8List(),
          ),
        )
        ..destroy();

      await heard;
      await sending;
    }, testOn: 'mac-os || linux');

    test('fails aloud when more of a socket is used than it has', () {
      expect(() => socket.write('x'), throwsNoSuchMethodError);
    });
  });
}
