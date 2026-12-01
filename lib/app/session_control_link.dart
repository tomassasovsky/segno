/// What the console's controls and its sessions hand each other, so that
/// neither `ControlCubit` nor `SessionCubit` calls the other.
///
/// - The pedal bindings in force ([inForce]), which `ControlCubit` keeps
///   current and a session save captures.
/// - A loaded session's own bindings ([loadBindings]), and the release of
///   every held momentary before a session transition ([releaseHeld]),
///   which `SessionCubit` sends and `ControlCubit` follows.
/// - The session commands a control can be assigned and the Sessions face's
///   Open and re-list ([newLoop], [save], [open], [refreshSessions]), which
///   `ControlCubit` sends and `SessionCubit` follows.
///
/// The bindings cross as their encoded string, so the session layer never
/// reads the binding model. Each follower runs inside the send, as a direct
/// call would: a save captures the bindings in the same step, and a load
/// applies them before the session says it loaded. With no follower a send
/// does nothing, which is what a surface without that cubit needs.
final class SessionControlLink {
  ({void Function(String encoded) bindings, void Function() release})? _control;
  ({
    void Function() newLoop,
    void Function() save,
    void Function(String id) open,
    void Function() refresh,
  })?
  _session;

  /// The encoded pedal bindings in force, which `ControlCubit` keeps
  /// current; empty before it has set them.
  String inForce = '';

  /// Follows a loaded session's bindings with [bindings] and a release of
  /// the held momentaries with [release], until [unfollowControl].
  void followControl({
    required void Function(String encoded) bindings,
    required void Function() release,
  }) => _control = (bindings: bindings, release: release);

  /// Stops following the session's bindings and releases.
  void unfollowControl() => _control = null;

  /// Follows the session commands until [unfollowSession].
  void followSession({
    required void Function() newLoop,
    required void Function() save,
    required void Function(String id) open,
    required void Function() refresh,
  }) => _session = (newLoop: newLoop, save: save, open: open, refresh: refresh);

  /// Stops following the session commands.
  void unfollowSession() => _session = null;

  /// Applies a loaded session's encoded pedal bindings.
  void loadBindings(String encoded) => _control?.bindings(encoded);

  /// Restores every held momentary, before a session transition.
  void releaseHeld() => _control?.release();

  /// Starts a new loop, as the Library's New does.
  void newLoop() => _session?.newLoop();

  /// Saves the session, as the Library's Save and Ctrl/Cmd+S do.
  void save() => _session?.save();

  /// Opens the session [id], as the Library's Open does.
  void open(String id) => _session?.open(id);

  /// Lists the sessions again, for the Sessions face.
  void refreshSessions() => _session?.refresh();
}
