import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/take_boards.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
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

  final _boards = TakeBoards();
  ({String takeId, Future<List<TakeTrackPedals>> tracks})? _pedals;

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

  /// The boards of the tracks of [takeId] as the take has them, or null when
  /// there is no such take.
  Future<TakePedalsReply?> pedals(String takeId, AppLocalizations l10n) async {
    final capture = await _find(takeId);
    if (capture == null) return null;
    return TakePedalsReply(
      _boards.boardsOf(takeId, await _pedalsOf(capture), l10n),
    );
  }

  /// The board of [track] with the pedals of [ask], or null when there is no
  /// such take or track.
  ///
  /// Throws: a [CompanionFormatException] for an [ask] that makes no sense.
  Future<TakeBoard?> setPedals(
    String takeId,
    String track,
    PedalsAsk ask,
    AppLocalizations l10n,
  ) async {
    final capture = await _find(takeId);
    if (capture == null) return null;
    for (final pedals in await _pedalsOf(capture)) {
      if (BoardPlace.track(pedals.channel).text == track) {
        return _boards.boardWith(takeId, pedals, ask, l10n);
      }
    }
    return null;
  }

  /// How far the remade sound [name] of [track] is, or null when there is no
  /// such take. It is put in the queue for [deviceId].
  Future<RemadeReply?> remade(
    String takeId,
    String track,
    String name, {
    required String deviceId,
  }) async {
    final capture = await _find(takeId);
    if (capture == null) return null;
    final sound = _remadeOf(capture, track, name, deviceId);
    if (sound == null) return const RemadeReply(RemadeState.unknown);
    return RemadeReply(
      switch (sound.state) {
        RemadeSoundState.waiting => RemadeState.waiting,
        RemadeSoundState.making => RemadeState.making,
        RemadeSoundState.ready => RemadeState.ready,
        RemadeSoundState.failed => RemadeState.failed,
        RemadeSoundState.noRoom => RemadeState.noRoom,
      },
      frames: sound.frames,
      total: sound.total,
      sampleRate: capture.sampleRate,
    );
  }

  /// Where [piece] of a remade sound is, or null when it is not ready.
  Future<RemadePiece?> remadePiece(
    String takeId,
    String track,
    String name,
    int piece, {
    required String deviceId,
  }) async {
    final capture = await _find(takeId);
    if (capture == null) return null;
    final sound = _remadeOf(capture, track, name, deviceId);
    if (sound == null) return null;
    final RemadeSound(:file, :frames, :total) = sound;
    final length = kRemadePieceSeconds * capture.sampleRate;
    final start = piece * length;
    final end = min(start + length, total);
    if (file == null || start >= end || end > frames) return null;
    return RemadePiece(
      path: file,
      start: RemadeSound.headerBytes + start * RemadeSound.frameBytes,
      bytes: (end - start) * RemadeSound.frameBytes,
    );
  }

  RemadeSound? _remadeOf(
    CaptureSummary capture,
    String track,
    String name,
    String deviceId,
  ) {
    final remake = _boards.remakeOf(capture.takeId, track, name);
    if (remake == null) return null;
    return performance.remadeSound(
      capture,
      remake,
      // A device wants a track as it was heard and without its mutes at once.
      owner: remake.isUnmuted ? '$deviceId unmuted' : deviceId,
    );
  }

  /// The pedals of [capture]. Those of the last take are kept: a finished take
  /// does not change, and each turn of a knob asks for them. A take that did
  /// not read is read again the next time.
  Future<List<TakeTrackPedals>> _pedalsOf(CaptureSummary capture) {
    if (_pedals case (:final takeId, :final tracks)
        when takeId == capture.takeId) {
      return tracks;
    }
    final tracks = _readPedals(capture);
    _pedals = (takeId: capture.takeId, tracks: tracks);
    return tracks;
  }

  Future<List<TakeTrackPedals>> _readPedals(CaptureSummary capture) async {
    var tracks = const <TakeTrackPedals>[];
    try {
      return tracks = await performance.readPedals(capture);
    } finally {
      if (tracks.isEmpty && _pedals?.takeId == capture.takeId) _pedals = null;
    }
  }

  @override
  Future<void> close() => _listed.close();
}
