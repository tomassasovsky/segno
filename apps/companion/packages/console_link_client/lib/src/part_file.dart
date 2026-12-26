import 'dart:async';
import 'dart:io';

import 'package:console_link_client/src/link_exception.dart';

/// What is on this device of a file so far: which version, and how much.
typedef PartFound = ({String etag, int bytes});

/// What a console sends of a file: its bytes from a place on, how many the
/// whole file has, and which version that is.
typedef PartBody = ({
  String etag,
  int from,
  int total,
  Stream<List<int>> bytes,
});

/// Puts a file at [to], and says how many bytes are there so far. What came of
/// it waits beside [to], also when the app dies, and the next call goes on from
/// there.
///
/// [ask] asks the console for the rest of what was found. The console decides
/// where it begins: at the start when it has another version by now. [stop]
/// ends whatever of that still runs, at the end or when nobody listens any
/// more. The cancelled subscription is done when the file is closed.
Stream<int> downloadPart({
  required String to,
  required Future<PartBody> Function(PartFound? found) ask,
  required void Function() stop,
}) {
  final part = _PartFile(to);
  final running = Completer<void>();
  var stopped = false;
  late final StreamController<int> progress;

  Future<void> run() async {
    final found = await part.find();
    if (stopped) return;
    final (:etag, :from, :total, :bytes) = await ask(found);
    if (from != 0 && from != found?.bytes) throw const BadReply();
    final file = await (from == 0 ? part.startOver(etag) : part.goOn());
    var there = from;
    try {
      progress.add(there);
      await for (final chunk in bytes) {
        if (stopped) return;
        await file.writeFrom(chunk);
        there += chunk.length;
        progress.add(there);
      }
      if (there != total) throw const NoConsole();
      await file.flush();
    } finally {
      await file.close();
    }
    await part.finish();
  }

  Future<void> runAndTell() async {
    try {
      await run();
    } on LinkException catch (error, stackTrace) {
      progress.addError(error, stackTrace);
    } on FileSystemException catch (_, stackTrace) {
      // Whatever the disk says, the file has no place on it.
      progress.addError(const NoSpace(), stackTrace);
    } on IOException catch (_, stackTrace) {
      progress.addError(const NoConsole(), stackTrace);
    } on TimeoutException catch (_, stackTrace) {
      progress.addError(const NoConsole(), stackTrace);
    } finally {
      stop();
      running.complete();
      unawaited(progress.close());
    }
  }

  progress = StreamController(
    onListen: runAndTell,
    onCancel: () {
      stopped = true;
      stop();
      return running.future;
    },
  );
  return progress.stream;
}

class _PartFile {
  new(this._to);

  final String _to;

  File get _part => File('$_to.part');
  File get _etag => File('$_to.part.etag');

  /// Null when nothing is there, or nothing says what it is part of.
  Future<PartFound?> find() async {
    try {
      final bytes = await _part.length();
      final etag = await _etag.readAsString();
      return bytes > 0 && etag.isNotEmpty ? (etag: etag, bytes: bytes) : null;
    } on FileSystemException {
      return null;
    }
  }

  Future<RandomAccessFile> goOn() => _part.open(mode: FileMode.append);

  Future<RandomAccessFile> startOver(String etag) async {
    await _part.parent.create(recursive: true);
    // Emptied before it gets its version: bytes of another one must never pass
    // for a part of this one.
    final file = await _part.open(mode: FileMode.write);
    await _etag.writeAsString(etag, flush: true);
    return file;
  }

  Future<void> finish() async {
    await _part.rename(_to);
    await _etag.delete();
  }
}
