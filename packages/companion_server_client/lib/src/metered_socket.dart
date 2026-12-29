import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// How much a device may send before a whole message is in it.
const int kMaxUnheardBytes = 1024 * 1024;

/// The socket under a WebSocket, which it cuts when too much arrives without a
/// whole message. The WebSocket limits a frame, but collects as many of them
/// for one message as the device sends.
class MeteredSocket extends Stream<Uint8List> implements Socket {
  /// Creates a [MeteredSocket] over [_socket].
  new(this._socket);

  final Socket _socket;
  int _unheard = 0;

  /// A whole message came out of the WebSocket.
  void heard() => _unheard = 0;

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _socket
      .map((chunk) {
        // Without this chunk: a message in it is heard only after this.
        if (_unheard > kMaxUnheardBytes) _socket.destroy();
        _unheard += chunk.length;
        return chunk;
      })
      .listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );

  @override
  Future<void> addStream(Stream<List<int>> stream) => _socket.addStream(stream);

  @override
  Future<void> close() => _socket.close();

  @override
  Future<void> get done => _socket.done;

  @override
  void destroy() => _socket.destroy();

  @override
  InternetAddress get remoteAddress => _socket.remoteAddress;

  @override
  int get remotePort => _socket.remotePort;

  // A WebSocket uses no more of it.
  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
