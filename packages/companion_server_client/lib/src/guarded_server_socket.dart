import 'dart:async';
import 'dart:io';

import 'package:companion_server_client/src/raw_socket_adapter.dart';
import 'package:companion_server_client/src/stranger_rate.dart';
import 'package:companion_server_client/src/take_downloads.dart';

/// Has Linux send evenly on a connection: `SO_MAX_PACING_RATE`, 47, of
/// `SOL_SOCKET`, 1.
///
/// A device that reads slowly leaves megabytes waiting in the system, which
/// would send a part of them at full speed each time the device takes some.
/// With those bursts the audio thread woke late about once a second, and now
/// and then the sound dropped out (SEG-324).
final RawSocketOption evenSending = RawSocketOption.fromInt(
  1,
  47,
  kDownloadBytesPerSecond,
);

/// How many connections one address may have open.
///
/// The app opens a new connection for each request. A device at work has about
/// eight: its link and the one before it that is not gone yet, a download and
/// the one it resumes, and a few requests for lists and pictures. This is three
/// times as many, for one that looks through its takes quickly.
const int kMaxConnectionsPerAddress = 24;

/// How many connections all addresses together may have open that no paired
/// device has used. One of them alone cannot take them all.
const int kMaxStrangerConnections = 2 * kMaxConnectionsPerAddress;

/// How many connections may be open in all: those of strangers, and all that
/// four linked devices may have. The console's app may have 1,024 files open
/// and uses about a hundred, so a flood leaves enough to record a take.
const int kMaxConnections =
    kMaxStrangerConnections + 4 * kMaxConnectionsPerAddress;

/// How long a device may take for the TLS handshake. The app waits 3 s for a
/// connection.
const Duration kHandshakeLimit = Duration(milliseconds: 2500);

/// Makes an encrypted connection of one that was accepted.
typedef Handshake = Future<RawSocket> Function(RawSocket socket);

/// The [ServerSocket] under the HTTP server. It passes on each connection once
/// that is encrypted, and ends one whose handshake takes too long. It ends each
/// one above the limits as soon as it arrives, so that no device on the network
/// can use up the files the console's app may have open.
///
/// The strangers have limits of their own, so they never keep out a paired
/// device from an address it has used since the server opened. A paired device
/// that comes from a new address is a stranger until its first request.
class GuardedServerSocket extends Stream<Socket> implements ServerSocket {
  /// Creates a [GuardedServerSocket] over [_socket], which does [_handshake]
  /// on each connection. Its time is [elapsed].
  new(
    this._socket, {
    required this._handshake,
    required Duration Function() elapsed,
  }) : _strangers = StrangerRate(
         elapsed,
         perAddress: kMaxStrangerHandshakesPerAddress,
         inAll: kMaxStrangerHandshakes,
       );

  final RawServerSocket _socket;
  final Handshake _handshake;
  final StrangerRate _strangers;

  /// The connections that are in their handshake, and what ends each.
  final Map<RawSocket, Timer> _shaking = {};

  /// The address of each connection that may still be open.
  final Map<RawSocket, String> _open = {};
  final Set<String> _paired = {};

  /// A paired device spoke from [address].
  void trust(String address) => _paired.add(address);

  @override
  StreamSubscription<Socket> listen(
    void Function(Socket event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _socket
      .where(_admit)
      .transform(StreamTransformer.fromHandlers(handleData: _encrypt))
      .listen(
        (socket) {
          try {
            onData?.call(socket);
          } on Exception {
            // The HTTP server sets an option first, which fails when the device
            // has just reset the connection.
            socket.destroy();
          }
        },
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );

  /// Does the handshake on [socket], and then passes it on to [encrypted].
  Future<void> _encrypt(RawSocket socket, EventSink<Socket> encrypted) async {
    _shaking[socket] = Timer(kHandshakeLimit, () => _giveUp(socket));
    final RawSocket over;
    try {
      over = await _handshake(socket);
    } on Exception {
      return _giveUp(socket);
    }
    final limit = _shaking.remove(socket);
    // It was given up at the last moment.
    if (limit == null) return;
    limit.cancel();
    encrypted.add(RawSocketAdapter(over, under: socket));
  }

  /// Ends [socket] in its handshake.
  void _giveUp(RawSocket socket) {
    _shaking.remove(socket)?.cancel();
    unawaited(socket.close());
  }

  /// Whether [socket] may go on. It ends one that may not.
  bool _admit(RawSocket socket) {
    final address = _addressOf(socket);
    if (address == null ||
        _isFull(address) ||
        !_paired.contains(address) && !_strangers.allows(address) ||
        !_pace(socket)) {
      unawaited(socket.close());
      return false;
    }
    _open[socket] = address;
    return true;
  }

  /// Sets [evenSending]. False when the system refuses it, or when the socket
  /// is closed.
  static bool _pace(RawSocket socket) {
    // The number is Linux's own. Only a console plays while it sends.
    if (!Platform.isLinux) return true;
    try {
      socket.setRawOption(evenSending);
      return true;
    } on Exception {
      return false;
    }
  }

  /// Whether there is no room for one more of [address]. Nothing says when a
  /// connection ends, so it asks each one, but only when there seems to be no
  /// room.
  bool _isFull(String address) {
    if (!_isOver(address)) return false;
    _open.removeWhere((socket, _) {
      if (_addressOf(socket) != null) return false;
      // One that the device reset may still have its file open.
      unawaited(socket.close());
      return true;
    });
    return _isOver(address);
  }

  bool _isOver(String address) {
    if (_open.length >= kMaxConnections) return true;
    var own = 0;
    var strangers = 0;
    for (final other in _open.values) {
      if (other == address) own++;
      if (!_paired.contains(other)) strangers++;
    }
    return own >= kMaxConnectionsPerAddress ||
        !_paired.contains(address) && strangers >= kMaxStrangerConnections;
  }

  /// Where [socket] comes from, or null when it is closed or was reset. The
  /// first throws a [SocketException] and the second an [OSError].
  static String? _addressOf(RawSocket socket) {
    try {
      return socket.remoteAddress.address;
    } on Exception {
      return null;
    }
  }

  @override
  int get port => _socket.port;

  @override
  InternetAddress get address => _socket.address;

  @override
  Future<ServerSocket> close() async {
    [..._shaking.keys].forEach(_giveUp);
    await _socket.close();
    return this;
  }
}
