import 'dart:async';
import 'dart:io';

import 'package:performance_repository/src/models/capture_summary.dart';
import 'package:segno_engine/segno_engine.dart';

/// Makes the listening copy (SEG-350) of every finished take that has none,
/// the newest first: a new take, one whose copy was interrupted, and one from
/// before there were copies are all the same case.
///
/// It gives way to recording. Nothing waits for it but a rename or a delete of
/// the very take it works on, and then only until the engine has let go of its
/// files.
class ListeningCopies {
  /// Creates the [ListeningCopies], which make nothing before [start].
  ///
  /// [_folder] is the copy's folder in a take, and [_hasCopy] says whether a
  /// take's is whole. [_mayWork] says whether nothing is recorded, finalized
  /// or rendered now, and [_hasRoom] whether so many bytes can be written
  /// beside a take. [_onMade] is told of each copy, and [_onFailed] of each
  /// take that gets none before the next start.
  new({
    required this._engine,
    required this._takes,
    required this._folder,
    required this._hasCopy,
    required this._mayWork,
    required this._hasRoom,
    required this._onMade,
    required this._onFailed,
    required this._poll,
  });

  final EnginePerformanceCapture _engine;
  final Future<List<CaptureSummary>> Function() _takes;
  final String _folder;
  final bool Function(CaptureSummary take) _hasCopy;
  final bool Function() _mayWork;
  final bool Function(String path, int bytes) _hasRoom;
  final void Function() _onMade;
  final void Function(CaptureSummary take, EngineResult why) _onFailed;
  final Duration _poll;

  /// How often [hold] asks whether the engine has stopped: a person waits.
  static const Duration _stopPoll = Duration(milliseconds: 5);

  /// The takes that failed, by id: the original is heard, and the next start
  /// tries again.
  final _failed = <String>{};

  /// The take the engine works on.
  String? _current;
  bool _started = false;
  bool _woken = false;
  bool _running = false;
  bool _disposed = false;
  int _holds = 0;

  bool get _mayGoOn => !_disposed && _holds == 0 && _mayWork();

  /// Makes copies from now on.
  void start() {
    _started = true;
    wake();
  }

  /// Looks for a take without a copy. To call when one may have come, and when
  /// what stopped the work may be over.
  void wake() {
    if (!_started) return;
    _woken = true;
    if (!_running) unawaited(_run());
  }

  /// Stops the work now, without waiting. The next [wake] takes it up again.
  void interrupt() {
    if (_current != null) _engine.listeningCopyCancel();
  }

  /// Keeps the files of the take in [dir] free until [release]: nothing new is
  /// begun, and work on that take has stopped when this completes.
  Future<void> hold(String dir) async {
    _holds++;
    if (_current != dir) return;
    _engine.listeningCopyCancel();
    while (_engine.listeningCopyResult() == null) {
      await Future<void>.delayed(_stopPoll);
    }
  }

  /// Ends a [hold].
  void release() {
    _holds--;
    wake();
  }

  /// Stops for good.
  void dispose() {
    _disposed = true;
    interrupt();
  }

  Future<void> _run() async {
    _running = true;
    try {
      while (_woken && _mayGoOn) {
        _woken = false;
        await _makeMissing();
      }
    } on Exception {
      // The takes do not list: the next wake tries again.
    } finally {
      _running = false;
    }
  }

  Future<void> _makeMissing() async {
    for (final take in await _takes()) {
      // Listed again when woken: the newest take comes first.
      if (!_mayGoOn || _woken) return;
      // Renamed or deleted since it was listed: that wakes this again.
      if (!Directory(take.path).existsSync()) continue;
      if (take.masterParts.isEmpty ||
          _failed.contains(take.takeId) ||
          _hasCopy(take)) {
        continue;
      }
      await _make(take);
    }
  }

  Future<void> _make(CaptureSummary take) async {
    var result = _clear(take);
    if (result == EngineResult.ok) {
      // 24 bits for each 32.
      final bytes =
          take.masterParts.fold(0, (sum, p) => sum + p.bytes) * 3 ~/ 4;
      if (!_hasRoom(take.path, bytes)) return;
      result = _engine.listeningCopyBegin(take.path, [
        for (final part in take.masterParts) part.file,
      ]);
    }
    if (result == EngineResult.ok) result = await _finished(take.path);
    if (_disposed || result == EngineResult.notReady) return;
    // Renamed or deleted as it ended.
    if (!Directory(take.path).existsSync()) return;
    if (result == EngineResult.ok && _hasCopy(take)) return _onMade();
    _failed.add(take.takeId);
    _onFailed(take, result);
  }

  /// Removes what is there of a copy of [take] that is not whole.
  EngineResult _clear(CaptureSummary take) {
    try {
      for (final name in [_folder, '$_folder.part']) {
        final left = Directory('${take.path}/$name');
        if (left.existsSync()) left.deleteSync(recursive: true);
      }
      return EngineResult.ok;
    } on FileSystemException {
      return EngineResult.device;
    }
  }

  /// How the work on the take in [dir] ended. Stops it when it may not go on.
  Future<EngineResult> _finished(String dir) async {
    _current = dir;
    try {
      while (true) {
        if (_disposed) return EngineResult.notReady;
        final result = _engine.listeningCopyResult();
        if (result != null) return result;
        if (!_mayWork()) _engine.listeningCopyCancel();
        await Future<void>.delayed(_poll);
      }
    } finally {
      _current = null;
    }
  }
}
