import 'package:segno/logging/log_sink.dart';

void _ignore(String _) {}

void _ignoreError(String _, {Object? error, StackTrace? stack}) {}

/// A log that keeps nothing, for a test that does not read it.
const LogSink silentLog = LogSink(
  info: _ignore,
  warn: _ignore,
  error: _ignoreError,
);

/// A log that keeps each line as `<level> <message>`, with an error's error
/// object, for a test that reads what a unit logged.
final class RecordingLog {
  /// The lines so far: `I …`, `W …` or `E …`.
  final lines = <String>[];

  /// The error objects logged with [lines]' errors, in order.
  final errors = <Object?>[];

  /// The sink to hand the unit under test.
  late final LogSink sink = LogSink(
    info: (message) => lines.add('I $message'),
    warn: (message) => lines.add('W $message'),
    error: (message, {error, stack}) {
      lines.add('E $message');
      errors.add(error);
    },
  );
}
