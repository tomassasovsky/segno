/// Whether this process runs on the console: Linux, with the appliance
/// image's update helper installed.
///
/// The composition root decides it once and `App` provides it, so a view
/// that shows a console-only control (Settings' Power) reads it instead of
/// probing the file system.
final class ApplianceHost {
  /// Creates an [ApplianceHost].
  const new({required this.isConsole});

  /// Whether this is the console.
  final bool isConsole;
}
