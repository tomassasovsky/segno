import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:edit_repository/src/mixdown.dart';
import 'package:edit_repository/src/mixdown_job.dart';

/// Writes a [MixdownJob] in an isolate of its own, once somebody listens to
/// its progress.
class MixdownWriter {
  /// Creates a [MixdownWriter].
  new(this._job, {required this._replace}) {
    _progress
      ..onListen = _start
      ..onCancel = _stop;
  }

  final MixdownJob _job;
  final bool _replace;
  final StreamController<Mixdown> _progress = StreamController();
  final ReceivePort _port = ReceivePort();
  final Completer<void> _ended = Completer();
  Future<Isolate>? _isolate;
  bool _isStopped = false;

  /// Whether the isolate said how it went.
  bool _isAnswered = false;

  /// How far it is. Without a listener any more it stops, and leaves nothing.
  Stream<Mixdown> get progress => _progress.stream;

  void _start() {
    final taken = _job.paths.where((path) => File(path).existsSync());
    if (!_replace && taken.isNotEmpty) {
      _progress.addError(MixdownExistsException(taken.first));
      return _end();
    }
    _port.listen(_hear);
    _isolate = Isolate.spawn(_work, (
      _job,
      _port.sendPort,
    ), onExit: _port.sendPort);
  }

  Future<void> _stop() async {
    if (_ended.isCompleted) return;
    _isStopped = true;
    (await _isolate)?.kill(priority: Isolate.immediate);
    await _ended.future;
  }

  static void _work((MixdownJob, SendPort) work) {
    final (job, port) = work;
    try {
      job.write(port.send);
      port.send(true);
    } on Exception catch (error) {
      port.send(error);
    }
  }

  void _hear(Object? message) {
    // Nothing comes after this: the isolate is gone.
    if (message == null) return _leave();
    if (_isStopped) return;
    switch (message) {
      case final double progress:
        _progress.add(Mixdown(progress: progress));
      case final Exception error:
        _isAnswered = true;
        _progress.addError(error);
      default:
        _isAnswered = true;
        _keep();
    }
  }

  // Without waiting in between, so nobody can stop it half way.
  void _keep() {
    for (final path in _job.paths) {
      try {
        File(MixdownJob.unfinished(path)).renameSync(path);
      } on FileSystemException {
        return _progress.addError(MixdownException(path));
      }
    }
    _progress.add(Mixdown(progress: 1, files: _job.paths));
  }

  void _leave() {
    for (final path in _job.paths) {
      try {
        File(MixdownJob.unfinished(path)).deleteSync();
      } on FileSystemException {
        // It has its name already, or was never begun.
      }
    }
    if (!_isAnswered && !_isStopped) {
      _progress.addError(MixdownException(_job.paths.first));
    }
    _end();
  }

  void _end() {
    _port.close();
    _ended.complete();
    unawaited(_progress.close());
  }
}
