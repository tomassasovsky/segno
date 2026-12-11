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
/// - A loaded session's own bindings ([loadBindings]) and the release of
///   every held momentary before a session transition ([releaseHeld]),
///   which the session layer sends and the control layer follows ([follow]).
/// - The session commands a control sends ([commands]), which the session
///   layer follows.
///
/// The bindings cross as their encoded string. A load's bindings and a
/// release are direct calls into the followers: they run inside the send,
/// so a load's bindings are applied before the session says it loaded, a
/// release happens before the session moves on, and a follower's throw
/// reaches the session, which rolls back or fails the boot on it. The
/// commands are a synchronous stream: the session runs each one on its
/// own, and the control does not wait on how it went. A send with no
/// follower does nothing.
class SessionControls {
  final _followers = <_Follower>[];
  final _commands = StreamController<SessionCommand>.broadcast(sync: true);

  String _bindingsInForce = '';

  /// The encoded pedal bindings in force; empty before any were set.
  String get bindingsInForce => _bindingsInForce;

  /// Sets the encoded pedal bindings in force. The control layer is the one
  /// writer: it calls this whenever its bindings change.
  // A method rather than a setter, so the one write reads as that act.
  // ignore: use_setters_to_change_properties
  void setBindingsInForce(String encoded) => _bindingsInForce = encoded;

  /// Follows each loaded session's encoded pedal bindings with
  /// [loadedBindings] and each release of held momentaries with [release].
  /// The control layer follows from its constructor and calls the returned
  /// function when it closes, which stops following.
  void Function() follow({
    required void Function(String encoded) loadedBindings,
    required void Function() release,
  }) {
    final follower = _Follower(loadedBindings, release);
    _followers.add(follower);
    return () => _followers.remove(follower);
  }

  /// Hands a loaded session's encoded pedal bindings to the followers. A
  /// follower's throw reaches the caller.
  void loadBindings(String encoded) {
    for (final follower in [..._followers]) {
      follower.loadedBindings(encoded);
    }
  }

  /// Asks the followers to restore every held momentary. A follower's throw
  /// reaches the caller.
  void releaseHeld() {
    for (final follower in [..._followers]) {
      follower.release();
    }
  }

  /// The session commands the controls send.
  Stream<SessionCommand> get commands => _commands.stream;

  /// Sends [command] to the session layer.
  void command(SessionCommand command) {
    _commands.add(command);
  }
}

/// One follower of the loaded bindings and the releases.
final class _Follower {
  new(this.loadedBindings, this.release);

  final void Function(String encoded) loadedBindings;
  final void Function() release;
}
