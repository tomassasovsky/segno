import 'dart:async';
import 'dart:io';

import 'package:performance_repository/src/models/capture_summary.dart';
import 'package:performance_repository/src/models/remade_sound.dart';
import 'package:performance_repository/src/models/track_remake.dart';
import 'package:segno_engine/segno_engine.dart';

/// Makes tracks of finished takes again with other pedals (SEG-349), one at a
/// time in the order they were asked for, and keeps them in a folder of their
/// own until the next start.
///
/// It gives way to recording, as the listening copies do. Nothing waits for it
/// but a rename or a delete of the very take it works on, and then only until
/// the engine has let go of its files.
class RemadeSounds {
  /// Creates the [RemadeSounds].
  ///
  /// [_folder] says where they are kept. [_mayWork] says whether nothing is
  /// recorded, finalized or rendered now, and [_hasRoom] whether so many bytes
  /// can be written in a folder. [_onFailed] is told of each sound of the take
  /// in a directory that could not be made.
  new({
    required this._engine,
    required this._folder,
    required this._mayWork,
    required this._hasRoom,
    required this._now,
    required this._onFailed,
    required this._poll,
  });

  final EnginePerformanceCapture _engine;
  final Future<String> Function() _folder;
  final bool Function() _mayWork;
  final bool Function(String path, int bytes) _hasRoom;
  final DateTime Function() _now;
  final void Function(String dir, EngineResult why) _onFailed;
  final Duration _poll;

  /// Above this the sounds that were asked for longest ago are removed.
  static const int _keptBytes = 2 * 1024 * 1024 * 1024;

  /// A sound asked for within this time may still be read, and stays.
  static const Duration _inUse = Duration(minutes: 1);

  /// How long a sound that was not made waits for the next try, unless a [wake]
  /// comes first.
  static const Duration _retryAfter = Duration(seconds: 5);

  /// How often [hold] asks whether the engine has stopped: a person waits.
  static const Duration _stopPoll = Duration(milliseconds: 5);

  /// Every sound, the one asked for longest ago first.
  final _sounds = <_Key, _Sound>{};

  /// The sounds still to make, with the one in hand.
  final _queue = <_Sound>[];

  /// The sound the engine works on.
  _Sound? _current;

  /// Whether the engine was asked to stop.
  bool _stopping = false;
  bool _running = false;
  bool _disposed = false;
  int _holds = 0;
  int _wakes = 0;

  /// Numbers the files, so that none has the name of one being stopped.
  int _files = 0;

  /// Removes what the last start left. Everything waits for it.
  late final Future<void> _emptied = _empty();

  bool get _mayGoOn => !_disposed && _holds == 0 && _mayWork();

  /// Empties the folder. To call when the app starts.
  void start() => unawaited(_emptied);

  /// Puts the sound of [remake] in [take] in the queue when it is not there,
  /// and says how far it is.
  ///
  /// It takes the place of another sound of that track that only [owner]
  /// waits for.
  RemadeSound ask(
    CaptureSummary take,
    TrackRemake remake, {
    required String owner,
  }) {
    _settle();
    final key = (
      takeId: take.takeId,
      channel: remake.channel,
      input: remake.input,
      name: remake.name,
    );
    _leaveOthers(owner, key);
    // Put back at the end: the first is the one asked for longest ago.
    var sound = _sounds.remove(key);
    if (sound == null || _isToMakeAgain(sound)) {
      sound = _Sound(
        key: key,
        dir: take.path,
        spec: remake.spec,
        total: take.durationFrames,
      );
      _queue.add(sound);
    }
    _sounds[key] = sound
      ..owners.add(owner)
      ..asked = _now();
    _start();
    return _describe(sound);
  }

  /// Goes on with the queue. To call when what stopped the work may be over.
  void wake() {
    _wakes++;
    _start();
  }

  /// Stops the work now, without waiting. The next [wake] begins the sound
  /// again.
  void interrupt() {
    if (_current == null) return;
    _stopping = true;
    _engine.remakeCancel();
  }

  /// Keeps the files of the take in [dir] free until [release]: nothing new is
  /// begun, and work on that take has stopped when this completes.
  Future<void> hold(String dir) async {
    _holds++;
    if (_current?.dir != dir) return;
    interrupt();
    while (!_settle()) {
      await Future<void>.delayed(_stopPoll);
    }
  }

  /// Ends a [hold].
  void release() {
    _holds--;
    wake();
  }

  /// The take in [from] is in [to] now. To call within a [hold].
  void moved(String from, String to) {
    for (final sound in _sounds.values) {
      if (sound.dir == from) sound.dir = to;
    }
  }

  /// Removes the sounds of the take in [dir]. To call within a [hold].
  void removeOf(String dir) {
    for (final sound in _sounds.values.toList()) {
      if (sound.dir == dir) _remove(sound);
    }
  }

  /// Stops for good.
  void dispose() {
    interrupt();
    _disposed = true;
  }

  Future<void> _empty() async {
    try {
      final folder = Directory(await _folder());
      if (folder.existsSync()) await folder.delete(recursive: true);
    } on Exception {
      // What is left goes at the next start.
    }
  }

  /// Takes [owner] off the sounds of the track that it waited for before
  /// [wanted], and drops those that nobody waits for now.
  void _leaveOthers(String owner, _Key wanted) {
    for (final other in _queue.toList()) {
      if (other.key != wanted &&
          other.key.takeId == wanted.takeId &&
          other.key.channel == wanted.channel &&
          other.key.input == wanted.input &&
          other.owners.remove(owner) &&
          other.owners.isEmpty) {
        _remove(other);
      }
    }
  }

  bool _isToMakeAgain(_Sound sound) => switch (sound.state) {
    RemadeSoundState.waiting || RemadeSoundState.making => false,
    RemadeSoundState.ready => !File(sound.file!).existsSync(),
    RemadeSoundState.failed || RemadeSoundState.noRoom =>
      sound.wakes != _wakes || _now().difference(sound.ended) >= _retryAfter,
  };

  RemadeSound _describe(_Sound sound) {
    if (identical(sound, _current) && !_stopping) {
      final frames = _engine.remakeFrames();
      return RemadeSound(
        state: RemadeSoundState.making,
        frames: frames,
        total: sound.total,
        file: frames > 0 ? '${sound.file}.part' : null,
      );
    }
    final ready = sound.state == RemadeSoundState.ready;
    return RemadeSound(
      state: sound.state,
      frames: ready ? sound.total : 0,
      total: sound.total,
      file: ready ? sound.file : null,
    );
  }

  void _start() {
    if (!_running && _queue.isNotEmpty) unawaited(_run());
  }

  Future<void> _run() async {
    _running = true;
    try {
      await _emptied;
      while (_mayGoOn) {
        _makeRoom();
        if (_queue.isEmpty) return;
        await _make(_queue.first);
      }
    } finally {
      _running = false;
    }
  }

  Future<void> _make(_Sound sound) async {
    final String folder;
    try {
      folder = await _folder();
      await Directory(folder).create(recursive: true);
    } on Exception {
      if (_queue.contains(sound)) _fail(sound, EngineResult.device);
      return;
    }
    // Something may have come in between: the queue is looked at again.
    if (!_mayGoOn || !identical(_queue.firstOrNull, sound)) return;
    if (!_makeRoomFor(
      folder,
      RemadeSound.headerBytes + sound.total * RemadeSound.frameBytes,
    )) {
      return _end(sound, RemadeSoundState.noRoom);
    }
    final file = '$folder/${_files++}.wav';
    sound.file = file;
    final begun = _engine.remakeBegin(sound.dir, spec: sound.spec, out: file);
    if (begun != EngineResult.ok) return _fail(sound, begun);
    _current = sound;
    _stopping = false;
    while (!_settle()) {
      if (!_mayWork()) interrupt();
      await Future<void>.delayed(_poll);
    }
  }

  /// Notes how the work in hand ended. False while it goes on.
  bool _settle() {
    final sound = _current;
    if (sound == null || _disposed) return true;
    final result = _engine.remakeResult();
    if (result == null) return false;
    _current = null;
    if (!_queue.contains(sound)) {
      // Nobody waits for it now, but it may have been whole already.
      _deleteFile(sound);
    } else if (result == EngineResult.ok && File(sound.file!).existsSync()) {
      sound
        ..bytes = File(sound.file!).lengthSync()
        ..total =
            (sound.bytes - RemadeSound.headerBytes) ~/ RemadeSound.frameBytes;
      _end(sound, RemadeSoundState.ready);
    } else if (result != EngineResult.notReady) {
      _fail(sound, result);
    }
    return true;
  }

  void _fail(_Sound sound, EngineResult why) {
    _end(sound, RemadeSoundState.failed);
    _onFailed(sound.dir, why);
  }

  void _end(_Sound sound, RemadeSoundState state) {
    _queue.remove(sound);
    sound
      ..state = state
      ..ended = _now()
      ..wakes = _wakes;
  }

  /// The sounds that are ready, the one asked for longest ago first.
  List<_Sound> get _kept => [
    for (final sound in _sounds.values)
      if (sound.state == RemadeSoundState.ready) sound,
  ];

  bool _isInUse(_Sound sound) => _now().difference(sound.asked) < _inUse;

  /// Whether [bytes] can be written in [folder], once the sounds asked for
  /// longest ago are removed as far as that needs.
  bool _makeRoomFor(String folder, int bytes) {
    for (final sound in _kept) {
      if (_hasRoom(folder, bytes)) return true;
      if (_isInUse(sound)) return false;
      _remove(sound);
    }
    return _hasRoom(folder, bytes);
  }

  /// Removes the sounds asked for longest ago while they take too much.
  void _makeRoom() {
    final kept = _kept;
    var bytes = kept.fold(0, (sum, sound) => sum + sound.bytes);
    for (final sound in kept) {
      if (bytes <= _keptBytes ||
          identical(sound, kept.last) ||
          _isInUse(sound)) {
        return;
      }
      _remove(sound);
      bytes -= sound.bytes;
    }
  }

  void _remove(_Sound sound) {
    _sounds.remove(sound.key);
    _queue.remove(sound);
    if (identical(sound, _current)) return interrupt();
    _deleteFile(sound);
  }

  void _deleteFile(_Sound sound) {
    final path = sound.file;
    if (path == null) return;
    try {
      final file = File(path);
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // It goes at the next start.
    }
  }
}

typedef _Key = ({String takeId, int? channel, int? input, String name});

/// One sound, from its first [RemadeSounds.ask] on.
class _Sound {
  new({
    required this.key,
    required this.dir,
    required this.spec,
    required this.total,
  });

  final _Key key;

  /// The take's directory, which a rename changes.
  String dir;
  final String spec;

  /// Who waits for it.
  final owners = <String>{};

  /// How far it is, but for [RemadeSoundState.making]: the engine knows that.
  RemadeSoundState state = RemadeSoundState.waiting;

  /// When it was last asked for.
  late DateTime asked;

  /// When it became ready or was given up, and the wakes until then.
  late DateTime ended;
  int wakes = 0;
  int total;

  /// Where the engine writes it, once begun.
  String? file;
  int bytes = 0;
}
