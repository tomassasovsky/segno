import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/src/companion_console.dart';
import 'package:companion_repository/src/device_link.dart';

/// Reads the console for all links at once, because each reading of its levels
/// and its playheads is only there one time. It rests while no device is there.
class LiveFeed {
  /// Creates a [LiveFeed].
  new({required this._console, required this._log});

  static const Duration _tick = Duration(milliseconds: 33);

  /// A look for new pictures comes every so many ticks, 4 times a second.
  static const int _ticksPerWave = 8;

  final CompanionConsole _console;
  final void Function(String message) _log;

  final Set<DeviceLink> _links = {};
  StreamSubscription<void>? _changes;
  Timer? _timer;
  int _ticks = 0;
  bool _readsLevels = false;
  Anchors? _anchors;

  /// Starts to feed [link].
  void add(DeviceLink link) {
    _links.add(link);
    _changes ??= _console.changes.listen((_) {
      for (final link in _links) {
        link.changed();
      }
    }, onError: (Object error) => _log('companion: no more changes: $error'));
    _timer ??= Timer.periodic(_tick, (_) => _guard(_read));
    _guard(() {
      _readAnchors();
      // What was said before still holds, but this link has not heard it.
      if (_anchors case final anchors?) link.moved(anchors);
    });
  }

  /// Stops to feed [link].
  void remove(DeviceLink link) {
    _links.remove(link);
    if (_links.isNotEmpty) return;
    _timer?.cancel();
    _timer = null;
    _readsLevels = false;
    _changes?.cancel().ignore();
    _changes = null;
  }

  void _read() {
    _readAnchors();
    _readLevels();
    _ticks = (_ticks + 1) % _ticksPerWave;
    if (_ticks != 0) return;
    for (final link in _links) {
      link.drawWaves();
    }
  }

  void _readAnchors() {
    final anchors = _console.anchors();
    if (anchors == null) return;
    _anchors = anchors;
    for (final link in _links) {
      link.moved(anchors);
    }
  }

  void _readLevels() {
    final shown = _links.where((link) => link.showsLevels);
    if (shown.isEmpty) {
      _readsLevels = false;
      return;
    }
    final levels = _console.levels();
    // After a pause the peaks are of all that time, not of now.
    if (_readsLevels) {
      for (final link in shown) {
        link.heard(levels);
      }
    }
    _readsLevels = true;
  }

  /// A console that cannot be read ends the links, which come back: nothing
  /// thrown here may reach the app, and the log is not to fill 30 times a
  /// second.
  void _guard(void Function() read) {
    try {
      read();
    } on Object catch (error) {
      _log('companion: the console could not be read: $error');
      for (final link in [..._links]) {
        remove(link);
        unawaited(link.end());
      }
    }
  }
}
