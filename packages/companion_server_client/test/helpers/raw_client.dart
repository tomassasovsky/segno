import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// An encrypted connection that says exactly what a test wants, which
/// `HttpClient` does not.
class RawClient {
  new _(this.socket) {
    socket.done.ignore();
    _hearing = socket.listen(
      _heard.add,
      onError: (_) => _ended.complete(),
      onDone: _ended.complete,
      cancelOnError: true,
    );
  }

  static Future<RawClient> connect(int port) async => RawClient._(
    await SecureSocket.connect(
      InternetAddress.loopbackIPv4,
      port,
      onBadCertificate: (_) => true,
    ),
  );

  final Socket socket;
  late final StreamSubscription<Uint8List> _hearing;
  final BytesBuilder _heard = BytesBuilder();
  final Completer<void> _ended = Completer();

  /// Done when the server closed the connection.
  Future<void> get ended => _ended.future;

  /// All that came so far.
  String get heard => latin1.decode(_heard.toBytes());

  /// Takes nothing any more, as a device that left the room.
  void stopReading() => _hearing.pause();

  /// Takes what is on its way again.
  void resumeReading() => _hearing.resume();

  void say(String text) => socket.add(utf8.encode(text));

  /// Asks for a WebSocket.
  void upgrade({required String token}) => say(
    'GET /ws HTTP/1.1\r\n'
    'Host: segno\r\n'
    'Authorization: Bearer $token\r\n'
    'Connection: keep-alive, Upgrade\r\n'
    'Upgrade: websocket\r\n'
    'Sec-WebSocket-Version: 13\r\n'
    'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
    '\r\n',
  );
}
