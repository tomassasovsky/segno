import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:companion_server_client/src/guarded_server_socket.dart';
import 'package:test/fake.dart';
import 'package:test/test.dart';

/// A connection from [_host], as the server sees it.
class _FakeSocket extends Fake implements Socket {
  new(this._host);

  final String _host;
  bool isClosed = false;

  /// The device reset it: the system knows no address, but the file is open.
  bool isReset = false;

  @override
  InternetAddress get remoteAddress {
    if (isClosed) throw const SocketException.closed();
    if (isReset) throw const OSError('Invalid argument', 22);
    return InternetAddress(_host);
  }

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

/// `SO_LINGER` of 0 s: closing the socket resets the connection.
final _resetOnClose = RawSocketOption(
  Platform.isMacOS ? 0xffff : 1,
  Platform.isMacOS ? 0x80 : 13,
  Int32List.fromList([1, 0]).buffer.asUint8List(),
);

/// How many files this process has open.
int _openFiles() => Directory('/dev/fd').listSync(followLinks: false).length;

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
      final closed = _FakeSocket('10.0.0.9')..isClosed = true;
      final reset = _FakeSocket('10.0.0.9')..isReset = true;
      under.arriving
        ..add(closed)
        ..add(reset);

      expect(admitted, isEmpty);
      expect(reset.isClosed, isTrue);
      expect(arrive('10.0.0.9', 1), hasLength(1));
    });

    test('ends a connection that was reset later when it makes room', () {
      final reset = arrive('10.0.0.9', kMaxConnectionsPerAddress).first
        ..isReset = true;

      expect(arrive('10.0.0.9', 2), hasLength(1));
      expect(reset.isClosed, isTrue);
    });

    test('ends a connection that its listener cannot take, and goes on', () {
      under = _FakeServerSocket();
      var isBroken = true;
      GuardedServerSocket(under).listen((_) {
        if (isBroken) throw const OSError('Invalid argument', 22);
      });
      expect(arrive('10.0.0.9', 1), isEmpty);

      isBroken = false;
      expect(arrive('10.0.0.9', 1), hasLength(1));
    });

    test('leaves no file open of connections that devices reset', () async {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final http = HttpServer.listenOn(GuardedServerSocket(socket));
      addTearDown(() async {
        await http.close(force: true);
        await socket.close();
      });
      final before = _openFiles();
      // They wait in the system until the server listens, so each one is reset
      // before it is accepted.
      for (var i = 0; i < 50; i++) {
        final client = await Socket.connect(socket.address, socket.port);
        client
          ..done.ignore()
          ..setRawOption(_resetOnClose)
          ..destroy();
      }

      http.listen((request) => unawaited(request.response.close()));
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final request = await client.get('127.0.0.1', socket.port, '/');
      expect((await request.close()).statusCode, HttpStatus.ok);
      for (var tries = 0; _openFiles() > before + 2 && tries < 100; tries++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      // The good connection may still have its two ends open.
      expect(_openFiles(), lessThanOrEqualTo(before + 2));
    }, testOn: 'mac-os || linux');

    test('is the socket under it', () async {
      expect((guarded.port, guarded.address), (7346, InternetAddress.anyIPv4));
      await guarded.close();
      expect(under.isClosed, isTrue);
    });
  });
}
