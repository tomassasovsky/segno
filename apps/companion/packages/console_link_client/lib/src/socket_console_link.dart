import 'dart:async';
import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/console_link_client.dart';

/// The [ConsoleLink] over a WebSocket.
class SocketConsoleLink implements ConsoleLink {
  /// Creates a [SocketConsoleLink] over [_socket], which is open.
  new(this._socket) {
    // It has no errors: whatever breaks it ends it.
    _socket.listen(_hear, onDone: () => _end(const LinkEnd()));
  }

  final WebSocket _socket;
  // In the turn of its frame, so that a clock reply is not later than it was.
  final StreamController<ServerMessage> _messages = StreamController(
    sync: true,
  );
  final Completer<LinkEnd> _done = Completer();

  @override
  Stream<ServerMessage> get messages => _messages.stream;

  @override
  Future<LinkEnd> get done => _done.future;

  void _hear(Object? frame) {
    if (_done.isCompleted) return;
    final ServerMessage? message;
    try {
      message = frame is String
          ? CompanionCodec.decodeServer(frame)
          : throw const CompanionFormatException('binary');
    } on CompanionFormatException {
      _leave(ByeReason.badMessage);
      return;
    }
    if (message == null) return;
    _messages.add(message);
    if (message case ServerBye(:final reason, :final protocol)) {
      _end(LinkEnd(reason: reason, protocol: protocol));
    }
  }

  @override
  void send(ClientMessage message) {
    if (!_done.isCompleted) _socket.add(CompanionCodec.encode(message));
  }

  @override
  Future<void> close() async => _leave(ByeReason.closing);

  void _leave(ByeReason reason) {
    send(ClientBye(reason));
    _end(LinkEnd(reason: reason));
  }

  void _end(LinkEnd how) {
    if (_done.isCompleted) return;
    _done.complete(how);
    unawaited(_messages.close());
    // It waits some seconds for a console that is gone. Nobody else has to.
    _socket.close().ignore();
  }
}
