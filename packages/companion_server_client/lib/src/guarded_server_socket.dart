import 'dart:async';
import 'dart:io';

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

/// The [ServerSocket] under the HTTP server. It ends each connection above the
/// limits as soon as it arrives, so that no device on the network can use up
/// the files the console's app may have open.
///
/// The strangers have a limit of their own, so they never keep out a paired
/// device from an address it has used since the server opened. A paired device
/// that comes from a new address is a stranger until its first request.
class GuardedServerSocket extends Stream<Socket> implements ServerSocket {
  /// Creates a [GuardedServerSocket] over [_socket].
  new(this._socket);

  final ServerSocket _socket;

  /// The address of each connection that may still be open.
  final Map<Socket, String> _open = {};
  final Set<String> _paired = {};

  /// A paired device spoke from [address].
  void trust(String address) => _paired.add(address);

  @override
  StreamSubscription<Socket> listen(
    void Function(Socket event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _socket.listen(
    (socket) {
      if (!_admit(socket)) return socket.destroy();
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

  bool _admit(Socket socket) {
    final address = _addressOf(socket);
    if (address == null || _isFull(address)) return false;
    _open[socket] = address;
    return true;
  }

  /// Whether there is no room for one more of [address]. Nothing says when a
  /// connection ends, so it asks each one, but only when there seems to be no
  /// room.
  bool _isFull(String address) {
    if (!_isOver(address)) return false;
    _open.removeWhere((socket, _) {
      if (_addressOf(socket) != null) return false;
      // One that the device reset may still have its file open.
      socket.destroy();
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
  static String? _addressOf(Socket socket) {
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
  Future<ServerSocket> close() => _socket.close();
}
