/// Where a unit's log lines go, at the application log's three levels.
///
/// A cubit, a settings owner or a coordinator takes one through its
/// constructor rather than writing the log file itself: the app passes
/// `AppLog.sink`, and a test passes a recording or a silent one. The
/// functions have `AppLog`'s own signatures.
final class LogSink {
  /// Creates a [LogSink] over [info], [warn] and [error].
  const new({required this.info, required this.warn, required this.error});

  /// An informational breadcrumb.
  final void Function(String message) info;

  /// A non-fatal warning.
  final void Function(String message) warn;

  /// An error, optionally with its error object and stack.
  final void Function(String message, {Object? error, StackTrace? stack}) error;
}
