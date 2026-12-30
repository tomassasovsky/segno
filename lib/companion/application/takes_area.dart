import 'dart:async';
import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/logging/log_sink.dart';

/// The recorded takes, for the companion app.
class TakesArea extends BridgeArea {
  /// Creates a [TakesArea].
  new({required this.looper, required this.performance, required this.log});

  /// The rig, which may play now.
  final LooperRepository looper;

  /// The takes.
  final PerformanceRepository performance;

  /// Where what went wrong goes.
  final LogSink log;

  final _listed = StreamController<void>.broadcast();
  List<CaptureSummary> _captures = const [];

  /// Null until the takes were listed once.
  TakesInfo? _info;

  /// Whether the takes have changed since they were listed. Listing reads
  /// every take's manifest, so it waits until somebody looks.
  bool _isStale = true;
  Future<void>? _listing;

  @override
  Iterable<Stream<Object?>> get wakes => [
    performance.capturesChanged.map((_) => _isStale = true),
    _listed.stream,
  ];

  @override
  void addTo(Map<String, StateValue> view, ViewAsk ask) {
    if (_isStale) unawaited(_list());
    if (_info case final info?) view[StateKeys.takes] = info;
  }

  Future<void> _list() =>
      _listing ??= _listNow().whenComplete(() => _listing = null);

  Future<void> _listNow() async {
    while (_isStale) {
      _isStale = false;
      try {
        final captures = await performance.listCaptures();
        final rendering = performance.renderingTake;
        _captures = captures;
        _info = TakesInfo([
          for (final capture in captures) _itemOf(capture, rendering),
        ]);
      } on Object catch (error, stack) {
        // The next change tries again.
        log.error('companion takes list', error: error, stack: stack);
      }
    }
    if (!_listed.isClosed) _listed.add(null);
  }

  static TakeItem _itemOf(CaptureSummary capture, String? rendering) =>
      TakeItem(
        id: capture.takeId,
        name: capture.name,
        // The device may be in another time zone, or set to one.
        at: capture.startedAt?.toUtc(),
        seconds:
            capture.duration.inMicroseconds / Duration.microsecondsPerSecond,
        stems: capture.stemsReady
            ? StemsStatus.ready
            : capture.path == rendering
            ? StemsStatus.coming
            : StemsStatus.none,
        bytes: capture.bytes,
      );

  /// The files of [takeId], or null when there is no such take.
  Future<ServedTake?> files(String takeId) async {
    final capture = await _find(takeId);
    if (capture == null) return null;
    final frames = {for (final part in capture.parts) part.file: part.frames};
    final files = <ServedFile>[];
    for (final file in performance.companionFiles(capture)) {
      final path = '${capture.path}/${file.path}';
      // A take can be on a slow disk, and this isolate also draws the screen.
      final stat = await FileStat.stat(path);
      if (stat.type != FileSystemEntityType.file) continue;
      files.add(
        ServedFile(
          name: file.name,
          path: path,
          bytes: stat.size,
          etag: '"${stat.size}-${stat.modified.microsecondsSinceEpoch}"',
          frames: frames[file.name],
        ),
      );
    }
    return ServedTake(files: files, sampleRate: capture.sampleRate);
  }

  /// The take [takeId] where it is now.
  Future<CaptureSummary?> _find(String takeId) async {
    if (_isStale || _listing != null) await _list();
    final capture = _listedAs(takeId);
    if (capture == null || Directory(capture.path).existsSync()) {
      return capture;
    }
    // It was renamed or deleted, and the news of that is still on its way.
    _isStale = true;
    await _list();
    return _listedAs(takeId);
  }

  CaptureSummary? _listedAs(String takeId) =>
      _captures.where((capture) => capture.takeId == takeId).firstOrNull;

  /// The picture of [takeId]. One that was never made waits until nothing
  /// plays and no take is recorded: it reads the whole recording.
  Future<PeaksReply> peaks(String takeId) async {
    final capture = await _find(takeId);
    if (capture == null) return const PeaksRefused(RouteReason.notFound);
    RouteReason? busy;
    final picture = await performance.takePicture(
      capture,
      mayRead: () {
        busy = performance.armedDirectory != null
            ? RouteReason.takeRunning
            : looper.lastState.isPlaying
            ? RouteReason.playing
            : null;
        return busy == null;
      },
    );
    return picture == null
        ? PeaksRefused(busy ?? RouteReason.notFound)
        : PeaksReady(picture);
  }

  @override
  Future<void> close() => _listed.close();
}
