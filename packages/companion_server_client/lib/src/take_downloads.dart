import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:companion_server_client/src/byte_range.dart';
import 'package:companion_server_client/src/served_take.dart';

/// How fast files leave, all devices together. One that streams memory as fast
/// as it can slows the console's audio callback (#1914).
const int kDownloadBytesPerSecond = 16 * 1024 * 1024;

/// How much of a file is read at a time.
const int _chunkBytes = 64 * 1024;

/// How long a device may take for one chunk.
const Duration _chunkLimit = Duration(seconds: 10);

/// Sends the files of takes: slowly, one to a device, and none while they are
/// paused.
class TakeDownloads {
  /// Creates a [TakeDownloads] that stops while [paused] says true.
  new({required Stream<bool> paused, required this._onError}) {
    _pausing = paused.listen((paused) {
      _isPaused = paused;
      if (paused) _cutAll();
    }, onError: _onError);
  }

  final void Function(Object error, StackTrace stackTrace) _onError;
  late final StreamSubscription<bool> _pausing;
  final Map<String, HttpResponse> _running = {};
  final Stopwatch _clock = Stopwatch()..start();
  bool _isPaused = false;
  // When the next chunk may be read, on [_clock].
  int _nextChunk = 0;

  /// Whether no file may be sent now.
  bool get isPaused => _isPaused;

  /// Answers [request] with [file], or with the part of it that it asks for.
  /// It ends the download that [deviceId] still has: after a drop of the
  /// network that one can hang for long, and the new one is its resume.
  Future<void> send(
    HttpRequest request,
    ServedFile file, {
    required String deviceId,
  }) async {
    final response = request.response;
    final total = file.bytes;
    final range = _isSameVersion(request, file)
        ? parseRange(_single(request, HttpHeaders.rangeHeader), total: total)
        : null;
    final (:start, :end) = range ?? (start: 0, end: total);
    response.headers
      ..contentType = ContentType.binary
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..set(HttpHeaders.etagHeader, file.etag);
    if (range != null && start >= end) {
      response
        ..statusCode = HttpStatus.requestedRangeNotSatisfiable
        ..contentLength = 0
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
      await response.close();
      return;
    }
    if (range != null) {
      response
        ..statusCode = HttpStatus.partialContent
        ..headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${end - 1}/$total',
        );
    }
    response.contentLength = end - start;
    if (_running[deviceId] case final older?) _cut(older);
    _running[deviceId] = response;
    try {
      await response.addStream(_read(file, start, end, deviceId, response));
      await response.close();
    } on Object catch (error, stackTrace) {
      // One that was cut has too few bytes, and that is no news.
      if (_running[deviceId] == response) _onError(error, stackTrace);
      _cut(response);
    } finally {
      if (_running[deviceId] == response) _running.remove(deviceId);
    }
  }

  /// Ends the download of [deviceId], if it has one.
  void end(String deviceId) {
    if (_running.remove(deviceId) case final response?) _cut(response);
  }

  /// Ends every download.
  Future<void> close() {
    _cutAll();
    return _pausing.cancel();
  }

  Stream<List<int>> _read(
    ServedFile served,
    int start,
    int end,
    String deviceId,
    HttpResponse response,
  ) async* {
    RandomAccessFile? file;
    try {
      file = await File(served.path).open();
      if (await file.length() != served.bytes) {
        throw const FileSystemException('The file changed');
      }
      await file.setPosition(start);
      for (var left = end - start; left > 0;) {
        await _turn();
        if (_running[deviceId] != response) return;
        response.deadline = _chunkLimit;
        final chunk = await file.read(min(left, _chunkBytes));
        if (chunk.isEmpty) throw const FileSystemException('The file ended');
        left -= chunk.length;
        yield chunk;
      }
    } on Object catch (error, stackTrace) {
      // Not thrown: when the device is gone, nobody listens to this stream any
      // more, and the error would be one that the console did not catch.
      if (_running[deviceId] == response) {
        _running.remove(deviceId);
        _onError(error, stackTrace);
      }
    } finally {
      await file?.close();
    }
  }

  /// Waits until another chunk may be read.
  Future<void> _turn() {
    final now = _clock.elapsedMicroseconds;
    final at = max(now, _nextChunk);
    _nextChunk =
        at +
        _chunkBytes * Duration.microsecondsPerSecond ~/ kDownloadBytesPerSecond;
    return Future.delayed(Duration(microseconds: at - now));
  }

  void _cutAll() {
    final responses = [..._running.values];
    _running.clear();
    responses.forEach(_cut);
  }

  // The one way to drop the connection of a response: closing it would wait
  // for a device that takes nothing.
  static void _cut(HttpResponse response) => response.deadline = Duration.zero;

  static bool _isSameVersion(HttpRequest request, ServedFile file) =>
      request.headers[HttpHeaders.ifRangeHeader] == null ||
      _single(request, HttpHeaders.ifRangeHeader) == file.etag;

  static String? _single(HttpRequest request, String header) =>
      switch (request.headers[header]) {
        [final value] => value,
        _ => null,
      };
}
