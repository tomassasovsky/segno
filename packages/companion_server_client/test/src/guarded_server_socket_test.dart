import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:companion_server_client/src/guarded_server_socket.dart';
import 'package:companion_server_client/src/stranger_rate.dart';
import 'package:companion_server_client/src/take_downloads.dart';
import 'package:test/fake.dart';
import 'package:test/test.dart';

/// A connection from [_host], as the server sees it.
class _FakeSocket extends Fake implements RawSocket {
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

  /// The system takes no option for it.
  bool isRefusing = false;

  @override
  void setRawOption(RawSocketOption option) {
    if (isRefusing) throw const OSError('Protocol not available', 92);
  }

  @override
  bool readEventsEnabled = true;

  @override
  bool writeEventsEnabled = true;

  @override
  StreamSubscription<RawSocketEvent> listen(
    void Function(RawSocketEvent event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => const Stream<RawSocketEvent>.empty().listen(onData);

  @override
  Future<RawSocket> close() async {
    isClosed = true;
    return this;
  }
}

class _FakeServerSocket extends Stream<RawSocket> implements RawServerSocket {
  final StreamController<RawSocket> arriving = StreamController(sync: true);
  bool isClosed = false;

  @override
  StreamSubscription<RawSocket> listen(
    void Function(RawSocket event)? onData, {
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
  Future<RawServerSocket> close() async {
    isClosed = true;
    return this;
  }
}

/// Keeps each connection that arrives at the real socket under it in [_seen].
class _SeenServerSocket extends _FakeServerSocket {
  new(this._socket, this._seen);

  final RawServerSocket _socket;
  final List<RawSocket> _seen;

  @override
  StreamSubscription<RawSocket> listen(
    void Function(RawSocket event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _socket
      .map((socket) {
        _seen.add(socket);
        return socket;
      })
      .listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );
}

/// `SO_LINGER` of 0 s: closing the socket resets the connection.
final _resetOnClose = RawSocketOption(
  Platform.isMacOS ? 0xffff : 1,
  Platform.isMacOS ? 0x80 : 13,
  Int32List.fromList([1, 0]).buffer.asUint8List(),
);

/// Whether the file of [socket] is still open. One that the device reset is,
/// until it is closed here: the system then knows no address and gives an
/// [OSError], where a closed one gives a [SocketException].
bool _isFileOpen(RawSocket socket) {
  try {
    socket.remoteAddress;
    return true;
  } on SocketException {
    return false;
  } on OSError {
    return true;
  }
}

void main() {
  group(GuardedServerSocket, () {
    late _FakeServerSocket under;
    late GuardedServerSocket guarded;
    late List<Socket> admitted;
    late Handshake handshake;

    /// How long it is from one connection to the next.
    late Duration pause;

    GuardedServerSocket guard(RawServerSocket socket) {
      var now = Duration.zero;
      return GuardedServerSocket(
        socket,
        handshake: (socket) => handshake(socket),
        elapsed: () => now += pause,
      );
    }

    setUp(() {
      under = _FakeServerSocket();
      admitted = [];
      handshake = Future.value;
      pause = const Duration(seconds: 1);
      guarded = guard(under)..listen(admitted.add);
    });

    /// [count] connections arrive from [host]. Gives those that stay open.
    Future<List<_FakeSocket>> arrive(String host, int count) async {
      final sockets = [for (var i = 0; i < count; i++) _FakeSocket(host)]
        ..forEach(under.arriving.add);
      await pumpEventQueue();
      return sockets..removeWhere((socket) => socket.isClosed);
    }

    test('ends what one address opens above its limit', () async {
      expect(
        await arrive('10.0.0.9', 300),
        hasLength(kMaxConnectionsPerAddress),
      );
      expect(admitted, hasLength(kMaxConnectionsPerAddress));
      expect(await arrive('10.0.0.2', 1), hasLength(1));
    });

    test('has room again when a connection ended', () async {
      final open = await arrive('10.0.0.9', kMaxConnectionsPerAddress);
      open.first.isClosed = true;

      expect(await arrive('10.0.0.9', 2), hasLength(1));
    });

    test('keeps no room that paired devices need for strangers', () async {
      final devices = ['10.0.0.2', '10.0.0.3', '10.0.0.4', '10.0.0.5']
        ..forEach(guarded.trust);
      final strangers = [
        for (var host = 20; host < 40; host++)
          ...await arrive('10.0.0.$host', 50),
      ];
      expect(strangers, hasLength(kMaxStrangerConnections));

      for (final device in devices) {
        expect(
          await arrive(device, kMaxConnectionsPerAddress),
          hasLength(kMaxConnectionsPerAddress),
        );
      }
      expect(admitted, hasLength(kMaxConnections));
      guarded.trust('10.0.0.6');
      expect(await arrive('10.0.0.6', 1), isEmpty);
    });

    test('begins only so many handshakes a second with strangers', () async {
      pause = Duration.zero;
      expect(
        await arrive('10.0.0.9', kMaxConnectionsPerAddress),
        hasLength(kMaxStrangerHandshakesPerAddress),
      );
      final others = [
        for (var host = 20; host < 40; host++)
          ...await arrive('10.0.0.$host', 1),
      ];
      expect(
        others,
        hasLength(kMaxStrangerHandshakes - kMaxStrangerHandshakesPerAddress),
      );

      // They never keep out a paired device.
      guarded.trust('10.0.0.2');
      expect(
        await arrive('10.0.0.2', kMaxConnectionsPerAddress),
        hasLength(kMaxConnectionsPerAddress),
      );
      pause = const Duration(seconds: 1);
      expect(await arrive('10.0.0.41', 1), hasLength(1));
    });

    test('goes on while a handshake takes its time, and counts it', () async {
      final slow = Completer<RawSocket>();
      handshake = (_) => slow.future;
      final shaking = await arrive('10.0.0.9', kMaxConnectionsPerAddress);
      expect(admitted, isEmpty);
      handshake = Future.value;
      expect(await arrive('10.0.0.9', 1), isEmpty);
      expect(await arrive('10.0.0.2', 1), hasLength(1));
      expect(admitted, hasLength(1));

      slow.complete(shaking.first);
      await pumpEventQueue();
      expect(admitted, hasLength(1 + kMaxConnectionsPerAddress));
    });

    test('ends a connection whose handshake fails', () async {
      handshake = (_) => Future.error(const HandshakeException());

      expect(await arrive('10.0.0.9', 1), isEmpty);
      expect(admitted, isEmpty);
    });

    test('ends the handshakes with itself, and passes none on', () async {
      final slow = Completer<RawSocket>();
      handshake = (_) => slow.future;
      final shaking = await arrive('10.0.0.9', 2);

      await guarded.close();
      expect(shaking.map((socket) => socket.isClosed), everyElement(isTrue));

      slow.complete(shaking.first);
      await pumpEventQueue();
      expect(admitted, isEmpty);
    });

    test('ends a connection that was gone before it was seen', () async {
      final closed = _FakeSocket('10.0.0.9')..isClosed = true;
      final reset = _FakeSocket('10.0.0.9')..isReset = true;
      under.arriving
        ..add(closed)
        ..add(reset);

      expect(reset.isClosed, isTrue);
      expect(await arrive('10.0.0.9', 1), hasLength(1));
      expect(admitted, hasLength(1));
    });

    test('ends a connection that was reset later when it makes room', () async {
      final open = await arrive('10.0.0.9', kMaxConnectionsPerAddress);
      open.first.isReset = true;

      expect(await arrive('10.0.0.9', 2), hasLength(1));
      expect(open.first.isClosed, isTrue);
    });

    test('ends a connection that its listener cannot take, and goes '
        'on', () async {
      under = _FakeServerSocket();
      var isBroken = true;
      guard(under).listen((_) {
        if (isBroken) throw const OSError('Invalid argument', 22);
      });
      expect(await arrive('10.0.0.9', 1), isEmpty);

      isBroken = false;
      expect(await arrive('10.0.0.9', 1), hasLength(1));
    });

    test('leaves no file open of connections that devices reset', () async {
      final socket = await RawServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final seen = <RawSocket>[];
      final http = HttpServer.listenOn(guard(_SeenServerSocket(socket, seen)));
      addTearDown(() async {
        await http.close(force: true);
        await socket.close();
      });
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
      for (var tries = 0; tries < 100; tries++) {
        if (seen.where(_isFileOpen).length <= 1) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      expect(seen, hasLength(51));
      // The good connection may still be open.
      expect(seen.where(_isFileOpen).length, lessThanOrEqualTo(1));
    }, testOn: 'mac-os || linux');

    test('ends a connection that the system cannot send evenly on', () {
      final socket = _FakeSocket('10.0.0.9')..isRefusing = true;
      under.arriving.add(socket);

      expect(socket.isClosed, isTrue);
      expect(admitted, isEmpty);
    }, testOn: 'linux');

    test('has the system send evenly to each device', () async {
      final socket = await RawServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(socket.close);
      final seen = <RawSocket>[];
      final arriving = guard(_SeenServerSocket(socket, seen)).first;
      final device = await Socket.connect(socket.address, socket.port);
      addTearDown(device.destroy);
      addTearDown((await arriving).destroy);

      // `SO_MAX_PACING_RATE`.
      final option = seen.single.getRawOption(
        RawSocketOption.fromInt(1, 47, 0),
      );
      expect(option.buffer.asInt32List(), [kDownloadBytesPerSecond]);
    }, testOn: 'linux');

    test('is the socket under it', () async {
      expect((guarded.port, guarded.address), (7346, InternetAddress.anyIPv4));
      await guarded.close();
      expect(under.isClosed, isTrue);
    });
  });
}
