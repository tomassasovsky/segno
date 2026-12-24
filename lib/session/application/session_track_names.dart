/// The track names' share of a Session (SEG-252), as the Session coordinator
/// sees them: what Save captures, what Open installs, and the console's names
/// a session saved before then opens with.
class SessionTrackNamesPort {
  /// Joins the functions of the names' owner.
  const new({
    required this.settle,
    required this.holdRenames,
    required this.current,
    required this.loadConsole,
    required this.install,
    required this.save,
  });

  /// Completes once the last run's names are read; throws when they cannot be.
  final Future<void> Function() settle;

  /// Holds the player's renames back until the future completes.
  final void Function(Future<void> end) holdRenames;

  /// The names the player gave, by channel.
  final Map<int, String> Function() current;

  /// The names the console kept before sessions carried their own.
  final Future<Map<int, String>> Function() loadConsole;

  /// Replaces every name with a session's.
  final Future<void> Function(Map<int, String> names) install;

  /// Writes the names on the tracks now again.
  final Future<void> Function() save;
}
