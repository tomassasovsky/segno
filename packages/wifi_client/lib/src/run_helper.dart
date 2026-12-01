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

/// A helper this client asked the composition root to start, and can stop.
/// The shape is `startProcess`'s (pipes, exit status and kill), the one the
/// composition root hands every helper client; this client reads the pipes
/// and kills it.
typedef RunningHelper = ({
  Stream<List<int>> stdout,
  Stream<List<int>> stderr,
  Future<int> exitCode,
  bool Function([ProcessSignal signal]) kill,
});

/// Starts a helper and leaves it running. The composition root passes a
/// wrapper around `startProcess`.
typedef StartHelper = Future<RunningHelper> Function(
  String executable,
  List<String> arguments,
);
