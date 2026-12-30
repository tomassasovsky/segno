import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/console_link_client.dart';

/// A link whose console the test plays: it reads what the app [sent] and
/// answers with [say].
class FakeConsoleLink implements ConsoleLink {
  final StreamController<ServerMessage> _messages = StreamController(
    sync: true,
  );
  final Completer<LinkEnd> _done = Completer();

  /// What the app said, in order.
  final List<ClientMessage> sent = [];

  /// Whether the link ended.
  bool get ended => _done.isCompleted;

  @override
  Stream<ServerMessage> get messages => _messages.stream;

  @override
  Future<LinkEnd> get done => _done.future;

  /// The console says [message].
  void say(ServerMessage message) => _messages.add(message);

  /// The link ends the way [how] says.
  void end([LinkEnd how = const LinkEnd()]) {
    if (ended) return;
    _done.complete(how);
    unawaited(_messages.close());
  }

  @override
  void send(ClientMessage message) {
    if (!ended) sent.add(message);
  }

  @override
  Future<void> close() async {
    send(const ClientBye());
    end(const LinkEnd(reason: ByeReason.closing));
  }
}
