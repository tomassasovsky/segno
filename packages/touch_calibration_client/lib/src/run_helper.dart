import 'dart:io';

/// Runs one helper to completion. The composition root passes `runProcess`
/// from `spawn_process`, so this package does not depend on it.
typedef RunHelper = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  String? stdin,
  Duration? timeout,
  bool killOnTimeout,
});
