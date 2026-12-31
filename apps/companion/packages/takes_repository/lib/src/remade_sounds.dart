import 'dart:async';
import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:takes_repository/src/remade_progress.dart';
import 'package:takes_repository/src/take_store.dart';
import 'package:wav_codec/wav_codec.dart';

/// Left and right, as 32-bit floats.
const int _channels = 2;
const int _frameBytes = _channels * 4;

/// Keeps the remade sounds of takes, in `remade/<track>/<name>/` of the folder
/// of each.
class RemadeSounds {
  /// Creates a [RemadeSounds].
  new({required this._link, required this._store});

  final ConsoleLinkClient _link;
  final TakeStore _store;

  // The console sends one piece at a time to a device, and cuts it for the
  // next one.
  Future<void> _turns = Future.value();

  /// Removes the remade sounds of the take [id] that are not in [names].
  Future<void> keep(String id, Set<String> names) => _inTurn(() async {
    final folder = (await _store.take(id))?.folder;
    if (folder == null) return;
    try {
      final tracks = Directory('${folder.path}/remade').listSync();
      for (final track in tracks.whereType<Directory>()) {
        var isEmpty = true;
        for (final sound in track.listSync()) {
          if (names.contains(_nameOf(sound))) {
            isEmpty = false;
          } else {
            await sound.delete(recursive: true);
          }
        }
        if (isEmpty) await track.delete();
      }
    } on FileSystemException {
      // There were none, or one stays until the next time.
    }
  });

  static String _nameOf(FileSystemEntity entity) =>
      entity.uri.pathSegments.lastWhere((segment) => segment.isNotEmpty);

  /// Runs [action] when those before it are over.
  Future<T> _inTurn<T>(Future<T> Function() action) {
    final result = _turns.then((_) => action());
    _turns = result.then((_) {}, onError: (_) {});
    return result;
  }
}

/// Brings a remade sound to this device, for as long as somebody listens to
/// [progress].
class RemadeFetch {
  /// Creates a [RemadeFetch] of the sound [_name] of [_track] of the take
  /// [_takeId], from the piece that has [frame] on.
  new(
    this._sounds, {
    required this._takeId,
    required this._access,
    required this._track,
    required this._name,
    required this.frame,
  });

  /// How long it waits before it asks again for what is not made yet, and for a
  /// console that records.
  static const _soon = Duration(milliseconds: 300);
  static const _later = Duration(seconds: 5);

  /// How often in a row a piece may not come before it gives up.
  static const _tries = 3;

  // A name comes from the console and becomes a folder here.
  static final _safeName = RegExp(r'^[\w-]+$');

  final RemadeSounds _sounds;
  final String _takeId;
  final ConsoleAccess? _access;
  final String _track;
  final String _name;

  /// The place in the take that is heard. Set it to go on with the piece there,
  /// after the one that comes now.
  int frame;

  late final StreamController<RemadeProgress> _progress = StreamController(
    onListen: () => unawaited(_run().whenComplete(_progress.close)),
    onCancel: _stop,
  );
  RemadeProgress? _shown;
  bool _isStopped = false;

  /// What it waits for now: a moment, or the next bytes of a piece.
  void Function()? _wake;
  StreamIterator<List<int>>? _bytes;
  Future<void>? _receiving;

  /// How far it is, to one listener. It ends after a step that is the last, and
  /// has no errors. To stop, cancel the subscription: the pieces that are here
  /// stay.
  ///
  /// Of a take that is not on this device nothing comes.
  Stream<RemadeProgress> get progress => _progress.stream;

  Future<void> _stop() async {
    _isStopped = true;
    _wake?.call();
    await _bytes?.cancel();
    await _receiving;
  }

  Future<void> _run() async {
    final take = (await _sounds._store.take(_takeId))?.folder;
    if (take == null || _isStopped) return;
    final place = BoardPlace.tryParse(_track);
    if (place == null || !_safeName.hasMatch(_name)) {
      return _progress.add(const RemadeProgress(.failed));
    }
    final track = place.text.replaceAll(':', '-');
    final folder = '${take.path}/remade/$track/$_name';
    // It is as long as the take.
    var pieces = _Pieces(folder, take.frames, take.sampleRate);
    if (pieces.areWhole) return _show(.whole, pieces);
    final access = _access;
    if (access == null) return _show(.notConnected, pieces);

    // What the console said of it, once it is whole there.
    RemadeReply? ready;
    var misses = 0;
    while (!_isStopped) {
      final RemadeReply reply;
      try {
        reply =
            ready ??
            await _sounds._link.remade(
              access,
              _takeId,
              track: _track,
              name: _name,
            );
      } on TakeRunning {
        _show(.recording, pieces);
        await _pause(_later);
        continue;
      } on LinkException {
        return _show(.notConnected, pieces);
      }
      switch (reply.state) {
        case .unknown:
          return _show(.unknown, pieces);
        case .failed:
          return _show(.failed, pieces);
        case .noRoom:
          return _show(.noRoomOnConsole, pieces);
        case .waiting:
        case .making when reply.total == 0:
          _show(.waiting, pieces);
          await _pause(_soon);
          continue;
        case .making || .ready:
          break;
      }
      if (reply.total != take.frames || reply.sampleRate != take.sampleRate) {
        // It is not of the take that is here.
        return _show(.failed, pieces);
      }
      if (reply.state == .ready) ready = reply;
      pieces = pieces.now;
      if (pieces.areWhole) return _show(.whole, pieces);
      _show(.coming, pieces);
      try {
        final made = ready?.total ?? reply.frames;
        if (await _sounds._inTurn(() => _bring(access, pieces, made))) {
          misses = 0;
          continue;
        }
      } on TakeRunning {
        ready = null;
        _show(.recording, pieces);
        await _pause(_later);
        continue;
      } on LinkException {
        // It was cut, as by a recording, or is gone on the console: what that
        // says now tells which.
        ready = null;
        if (++misses == _tries) return _show(.notConnected, pieces);
      } on FileSystemException {
        return _show(.noRoomHere, pieces);
      }
      await _pause(_soon);
    }
  }

  /// Gets the next piece of the [made] frames that the console has. Whether
  /// there was one to get.
  Future<bool> _bring(ConsoleAccess access, _Pieces before, int made) async {
    if (_isStopped) return false;
    // Again, because another fetch of the same sound can have been before.
    final pieces = before.now;
    final piece = pieces.nextFrom(frame, made: made);
    if (piece == null) return pieces.areWhole;
    final receiving = _receive(access, pieces, piece);
    _receiving = receiving.then((_) {}, onError: (_) {});
    await receiving;
    return true;
  }

  /// Puts [piece] in its file, which is there only when all of it came.
  Future<void> _receive(ConsoleAccess access, _Pieces pieces, int piece) async {
    final length = pieces.framesOf(piece) * _frameBytes;
    final to = pieces.pathOf(piece);
    final part = File('$to.part');
    await part.parent.create(recursive: true);
    try {
      final file = await part.open(mode: .write);
      try {
        await file.writeFrom(
          WavCodec.float32Header(
            dataBytes: length,
            sampleRate: pieces.sampleRate,
            channels: _channels,
          ),
        );
        if (await _write(access, piece, file) != length) {
          throw const NoConsole();
        }
        await file.flush();
      } finally {
        await file.close();
      }
      await part.rename(to);
    } on Object {
      await part.delete();
      rethrow;
    }
  }

  /// Writes the bytes of [piece] to [file], and says how many came.
  Future<int> _write(
    ConsoleAccess access,
    int piece,
    RandomAccessFile file,
  ) async {
    final bytes = _bytes = StreamIterator(
      _sounds._link.remadePiece(
        access,
        _takeId,
        track: _track,
        name: _name,
        piece: piece,
      ),
    );
    var there = 0;
    try {
      while (!_isStopped && await bytes.moveNext()) {
        // Once it is stopped there is no current one.
        final chunk = bytes.current;
        await file.writeFrom(chunk);
        there += chunk.length;
      }
      return there;
    } finally {
      _bytes = null;
      await bytes.cancel();
    }
  }

  /// Waits for [time], or until somebody stops it.
  Future<void> _pause(Duration time) async {
    if (_isStopped) return;
    final done = Completer<void>();
    void wake() {
      if (!done.isCompleted) done.complete();
    }

    final timer = Timer(time, wake);
    _wake = wake;
    await done.future;
    timer.cancel();
  }

  void _show(RemadeStep step, _Pieces pieces) {
    final next = RemadeProgress(
      step,
      here: pieces.here.length,
      total: pieces.count,
    );
    if (next == _shown) return;
    _progress.add(_shown = next);
  }
}

/// The pieces of a remade sound: how many there are, and which are here.
class _Pieces {
  /// Those of a sound of [_frames] in [_folder].
  new(this._folder, this._frames, this.sampleRate) {
    here = {
      for (var piece = 0; piece < count; piece++)
        if (File(pathOf(piece)).existsSync()) piece,
    };
  }

  final String _folder;
  final int _frames;

  /// The sample rate of the sound, in Hz.
  final int sampleRate;

  /// The numbers of those that are here.
  late final Set<int> here;

  int get _length => kRemadePieceSeconds * sampleRate;

  /// How many there are.
  int get count => (_frames + _length - 1) ~/ _length;

  bool get areWhole => here.length == count;

  /// The same, with those that came since.
  _Pieces get now => _Pieces(_folder, _frames, sampleRate);

  /// The path of [piece].
  String pathOf(int piece) => '$_folder/${'$piece'.padLeft(4, '0')}.wav';

  /// How many frames [piece] has. The last one is shorter.
  int framesOf(int piece) =>
      piece == count - 1 ? _frames - piece * _length : _length;

  /// The first piece that is not here, from the one that has [frame] to the end
  /// and then from the start. Null when the [made] frames have none.
  int? nextFrom(int frame, {required int made}) {
    final first = (frame ~/ _length).clamp(0, count - 1);
    for (var i = 0; i < count; i++) {
      final piece = (first + i) % count;
      if (!here.contains(piece) && piece * _length + framesOf(piece) <= made) {
        return piece;
      }
    }
    return null;
  }
}
