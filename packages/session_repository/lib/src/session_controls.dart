import 'dart:async';

/// A session command a console control can be assigned, or one of the
/// Sessions face's.
sealed class SessionCommand {
  const new();
}

/// Starts a new session, as the Library's New does.
final class NewSessionCommand extends SessionCommand {
  /// Creates a [NewSessionCommand].
  const new();
}

/// Saves the session, as the Library's Save and Ctrl/Cmd+S do.
final class SaveSessionCommand extends SessionCommand {
  /// Creates a [SaveSessionCommand].
  const new();
}

/// Opens the session [id], as the Library's Open does.
final class OpenSessionCommand extends SessionCommand {
  /// Creates an [OpenSessionCommand] for [id].
  const new(this.id);

  /// The session to open.
  final String id;
}

/// Lists the sessions again, for the Sessions face.
final class RefreshSessionsCommand extends SessionCommand {
  /// Creates a [RefreshSessionsCommand].
  const new();
}

/// What the console's controls and its sessions share, so neither the
/// control layer nor the session layer calls the other.
///
/// - The encoded pedal bindings in force ([bindingsInForce]), which the
///   control layer keeps current and a session save captures.
/// - A loaded session's own bindings ([loadedBindings]) and the release of
///   every held momentary before a session transition ([releases]), which
///   the session layer sends and the control layer follows.
/// - The session commands a control sends ([commands]), which the session
///   layer follows.
///
/// The bindings cross as their encoded string. Every stream is synchronous:
/// a follower runs inside the send, so a load's bindings are applied before
/// the session says it loaded, and a release happens before the session
/// moves on. A send with no follower does nothing. A follower stops by
/// cancelling its subscription.
class SessionControls {
  final _loaded = StreamController<String>.broadcast(sync: true);
  final _releases = StreamController<void>.broadcast(sync: true);
  final _commands = StreamController<SessionCommand>.broadcast(sync: true);

  String _bindingsInForce = '';

  /// The encoded pedal bindings in force; empty before any were set.
  String get bindingsInForce => _bindingsInForce;

  /// Sets the encoded pedal bindings in force. The control layer is the one
  /// writer: it calls this whenever its bindings change.
  // A method rather than a setter, so the one write reads as that act.
  // ignore: use_setters_to_change_properties
  void setBindingsInForce(String encoded) => _bindingsInForce = encoded;

  /// Each loaded session's own encoded pedal bindings.
  Stream<String> get loadedBindings => _loaded.stream;

  /// Hands a loaded session's encoded pedal bindings to the controls.
  void loadBindings(String encoded) {
    _loaded.add(encoded);
  }

  /// Each request to restore every held momentary.
  Stream<void> get releases => _releases.stream;

  /// Asks the controls to restore every held momentary.
  void releaseHeld() {
    _releases.add(null);
  }

  /// The session commands the controls send.
  Stream<SessionCommand> get commands => _commands.stream;

  /// Sends [command] to the session layer.
  void command(SessionCommand command) {
    _commands.add(command);
  }
}
