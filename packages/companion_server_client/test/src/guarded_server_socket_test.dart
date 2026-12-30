import 'dart:async';
import 'dart:io';

import 'package:companion_server_client/src/guarded_server_socket.dart';
import 'package:test/fake.dart';
import 'package:test/test.dart';

/// A connection from [_host], as the server sees it.
class _FakeSocket extends Fake implements Socket {
  new(this._host);

  final String _host;
  bool isClosed = false;

  @override
  InternetAddress get remoteAddress =>
      isClosed ? throw const SocketException.closed() : InternetAddress(_host);

  @override
  void destroy() => isClosed = true;
}

class _FakeServerSocket extends Stream<Socket> implements ServerSocket {
  final StreamController<Socket> arriving = StreamController(sync: true);
  bool isClosed = false;

  @override
  StreamSubscription<Socket> listen(
    void Function(Socket event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => arriving.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  int get port => 7346;

  @override
  InternetAddress get address => InternetAddress.anyIPv4;

  @override
  Future<ServerSocket> close() async {
    isClosed = true;
    return this;
  }
}

void main() {
  group(GuardedServerSocket, () {
    late _FakeServerSocket under;
    late GuardedServerSocket guarded;
    late List<Socket> admitted;

    setUp(() {
      under = _FakeServerSocket();
      admitted = [];
      guarded = GuardedServerSocket(under)..listen(admitted.add);
    });

    /// [count] connections arrive from [host]. Gives those that stay open.
    List<_FakeSocket> arrive(String host, int count) =>
        [for (var i = 0; i < count; i++) _FakeSocket(host)]
          ..forEach(under.arriving.add)
          ..removeWhere((socket) => socket.isClosed);

    test('ends what one address opens above its limit', () {
      expect(arrive('10.0.0.9', 300), hasLength(kMaxConnectionsPerAddress));
      expect(admitted, hasLength(kMaxConnectionsPerAddress));
      expect(arrive('10.0.0.2', 1), hasLength(1));
    });

    test('has room again when a connection ended', () {
      arrive('10.0.0.9', kMaxConnectionsPerAddress).first.destroy();

      expect(arrive('10.0.0.9', 2), hasLength(1));
    });

    test('keeps no room that paired devices need for strangers', () {
      final devices = ['10.0.0.2', '10.0.0.3', '10.0.0.4', '10.0.0.5']
        ..forEach(guarded.trust);
      final strangers = [
        for (var host = 20; host < 40; host++) ...arrive('10.0.0.$host', 50),
      ];
      expect(strangers, hasLength(kMaxStrangerConnections));

      for (final device in devices) {
        expect(
          arrive(device, kMaxConnectionsPerAddress),
          hasLength(kMaxConnectionsPerAddress),
        );
      }
      expect(admitted, hasLength(kMaxConnections));
      guarded.trust('10.0.0.6');
      expect(arrive('10.0.0.6', 1), isEmpty);
    });

    test('ends a connection that was gone before it was seen', () {
      under.arriving.add(_FakeSocket('10.0.0.9')..isClosed = true);

      expect(admitted, isEmpty);
    });

    test('is the socket under it', () async {
      expect((guarded.port, guarded.address), (7346, InternetAddress.anyIPv4));
      await guarded.close();
      expect(under.isClosed, isTrue);
    });
  });
}
