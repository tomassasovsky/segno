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
/// - The signals that a session loaded ([sessionLoaded]) and that the one
///   loaded is a new session ([newSessionStarted]), and the release of every
///   held momentary before a session transition ([releaseHeld]), which the
///   session layer sends and the control layer follows ([follow]).
/// - The session commands a control sends ([commands]), which the session
///   layer follows.
///
/// A load signal and a release are direct calls into the followers: they
/// run inside the send, so the control layer has settled a load before the
/// session says it loaded, a release happens before the session moves on,
/// and a follower's throw reaches the session, which rolls back or fails the
/// boot on it. The commands are a synchronous stream: the session runs each
/// one on its own, and the control does not wait on how it went. A send with
/// no follower does nothing.
class SessionControls {
  final _followers = <_Follower>[];
  final _commands = StreamController<SessionCommand>.broadcast(sync: true);

  /// Follows each session load with [loaded], each new session with
  /// [newSession] after its load, and each release of held momentaries with
  /// [release]. The control layer follows from its
  /// constructor and calls the returned function when it closes, which stops
  /// following.
  void Function() follow({
    required void Function() loaded,
    required void Function() release,
    void Function()? newSession,
  }) {
    final follower = _Follower(loaded, release, newSession);
    _followers.add(follower);
    return () => _followers.remove(follower);
  }

  /// Tells the followers a session was loaded. A follower's throw reaches
  /// the caller.
  void sessionLoaded() {
    for (final follower in [..._followers]) {
      follower.loaded();
    }
  }

  /// Tells the followers the session just loaded is a new one. A follower's
  /// throw reaches the caller.
  void newSessionStarted() {
    for (final follower in [..._followers]) {
      follower.newSession?.call();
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

/// One follower of the session loads and the releases.
final class _Follower {
  new(this.loaded, this.release, this.newSession);

  final void Function() loaded;
  final void Function() release;
  final void Function()? newSession;
}
