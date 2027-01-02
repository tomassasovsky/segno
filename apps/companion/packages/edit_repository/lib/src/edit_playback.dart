import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:daw_export/daw_export.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:edit_repository/src/edit_run.dart';
import 'package:edit_repository/src/edit_sound.dart';
import 'package:edit_repository/src/edit_source.dart';
import 'package:edit_repository/src/remade_sound.dart';
import 'package:edit_repository/src/take_edit.dart';
import 'package:equatable/equatable.dart';
import 'package:take_player_client/take_player_client.dart';
import 'package:wav_codec/wav_codec.dart';

/// Plays one edit at a time: it plans the voices of a [TakePlayer] a little
/// ahead of what is heard.
///
/// The files of the take are open while it plays. Of a remade sound only the
/// pieces are that are soon to be heard: the player keeps 512 KB of each open
/// file in memory, and a long take has hundreds.
class EditPlayback {
  /// Creates an [EditPlayback].
  new({required this._player, required this._documents});

  /// How far ahead a change is planned while it plays. The next one waits until
  /// it is heard, so a finger on a fader does not use up the voices.
  static const Duration _ahead = Duration(milliseconds: 150);

  /// How long the player takes to end what sounds before a change.
  static const Duration _handover = Duration(milliseconds: 20);

  /// How far ahead voices are planned. The player has room for 64, and a short
  /// loop needs some for each time round.
  static const Duration _horizon = Duration(seconds: 2);

  final TakePlayer _player;
  final DocumentStore _documents;
  final StreamController<double?> _column = StreamController.broadcast(
    sync: true,
  );

  // The files that are open.
  final Set<PlayerSource> _open = {};

  // The pieces that were closed last, by path.
  final Map<String, Future<void>> _closing = {};

  // The pieces that did not open. They count as not here, until others come.
  final Set<String> _broken = {};

  // Counts how often other pieces were here.
  int _pieces = 0;

  // The file with the clicks of each rate, written once by each start of the
  // app: one that was cut short does not stay, and none changes while it plays.
  final Map<int, Future<String>> _clickFiles = {};

  // Counts what starts and stops: whoever finds another number was replaced.
  int _run = 0;

  // The number of the start that still opens its files, or null.
  int? _starting;
  _Playing? _playing;

  /// Where in the columns it plays, and null once nothing plays any more.
  Stream<double?> get column => _column.stream;

  /// Opens the files of [edit], so that [play] waits for none.
  ///
  /// Throws: an [EditSourceException] when one is not there.
  Future<void> prepare(TakeEdit edit) async {
    final files = await _load(
      edit,
      run: _run,
      passOf: (files) => _Pass(edit, files, clock: 0, from: 0),
    );
    // What plays, or is about to, still needs its own.
    if (files == null || _playing != null || _starting != null) return;
    _closeOthers(edit, files);
  }

  /// Plays [edit] from [fromColumn].
  ///
  /// Throws: an [EditSourceException] when a file is not there. What plays
  /// already goes on then.
  Future<void> play(
    TakeEdit edit, {
    required double fromColumn,
    EditLoop? loop,
    bool click = false,
  }) async {
    final frame = _frameAt(edit, fromColumn);
    if (_playing case final playing? when playing.source == edit.source) {
      return await _change(playing, (
        edit: edit,
        loop: loop,
        click: click,
        frame: frame,
      ));
    }
    final run = await _end();
    if (run != _run) return;
    _Pass passOf(_Files files) =>
        _Pass(edit, files, clock: 0, from: frame, loop: loop, click: click);
    _starting = run;
    final _Files? files;
    try {
      await _player.claim(_lose);
      files = await _load(edit, run: run, click: click, passOf: passOf);
    } finally {
      if (_starting == run) _starting = null;
    }
    if (files == null || run != _run) return;
    _closeOthers(edit, files);
    final pass = passOf(files);
    // A lane has no file when the take came without it.
    final first = files.wetPaths
        .map((path) => files!.sources[path])
        .nonNulls
        .firstOrNull;
    if (first == null || pass.end == 0) return _column.add(null);
    final playing = _playing = _Playing(
      edit.source,
      edit.sampleRate,
      first: pass,
      clock: _player.position.listen(_hear),
    );
    playing.neededUntil[first.path] = _framesOf(_handover, playing.rate);
    // The clock starts with the first voice, and there can be silence first.
    _player.schedule(
      first,
      const VoicePlan(
        at: Duration.zero,
        from: Duration.zero,
        length: _handover,
        levels: [VoiceLevel(Duration.zero, 0)],
      ),
    );
    _plan(playing);
  }

  /// Goes on with [edit] where it is. It does nothing while nothing plays.
  Future<void> change(
    TakeEdit edit, {
    EditLoop? loop,
    bool click = false,
  }) async {
    final playing = _playing;
    if (playing == null || playing.source != edit.source) return;
    await _change(playing, (
      edit: edit,
      loop: loop,
      click: click,
      // Where the player last asked for, when that is not heard yet.
      frame: playing.wanted?.frame,
    ));
  }

  /// Goes on with the pieces of remade sounds that are here now.
  Future<void> piecesChanged() async {
    _broken.clear();
    await _choosePieces();
  }

  Future<void> _choosePieces() async {
    // Whoever opens files now chooses again.
    _pieces++;
    final playing = _playing;
    if (playing == null) return;
    final _Pass(:edit, :loop, :click) = playing.passes.last;
    playing.wanted ??= (edit: edit, loop: loop, click: click, frame: null);
    await _handOver(playing);
  }

  /// Stops it.
  Future<void> stop() => _end();

  Future<void> _change(_Playing playing, _Wanted wanted) {
    playing.wanted = wanted;
    return _handOver(playing);
  }

  /// Puts what is wanted in place of what plays, as soon as that can be.
  Future<void> _handOver(_Playing playing) async {
    if (playing.isLoading || playing.heard < playing.changedAt) return;
    while (playing.wanted != null) {
      final wanted = playing.wanted!;
      final (:edit, :loop, :click, :frame) = wanted;
      _Pass passOf(_Files files) {
        final at = playing.heard + _framesOf(_ahead, playing.rate);
        final before = playing.passes.lastWhere((pass) => pass.clock <= at);
        return _Pass(
          edit,
          files,
          clock: at,
          from: frame ?? _sameSound(before.edit, edit, before.frameAt(at)),
          loop: loop,
          click: click,
          rise: _framesOf(_handover, playing.rate),
        );
      }

      final _Files? files;
      playing.isLoading = true;
      try {
        files = await _load(edit, run: _run, click: click, passOf: passOf);
      } on EditSourceException {
        playing.wanted = null;
        rethrow;
      } finally {
        playing.isLoading = false;
      }
      if (files == null || playing != _playing) return;
      // Another one came while the files were opened.
      if (!identical(wanted, playing.wanted)) continue;
      playing.wanted = null;

      final last = playing.passes.last;
      if (frame == null &&
          edit == last.edit &&
          loop == last.loop &&
          click == last.click &&
          files == last.files) {
        // A piece came that is of nothing in it.
        continue;
      }
      final pass = passOf(files);
      final at = playing.changedAt = pass.clock;
      _player.endAt(_timeOf(at, playing.rate));
      for (final pass in playing.passes) {
        pass.voices.clear();
      }
      playing.passes
        ..removeWhere((pass) => pass.clock > at)
        ..add(pass);
      playing.sources.addAll(files.sources);
      final over = at + _framesOf(_handover, playing.rate);
      playing.neededUntil.updateAll((_, end) => math.min(end, over));
      _plan(playing);
    }
  }

  Future<int> _end() async {
    final run = ++_run;
    if (_leave()) await _player.stopAll();
    return run;
  }

  /// Someone else has the player now, whose voices are not to be stopped.
  void _lose() {
    final isStarting = _starting == _run;
    _run++;
    // Whoever started it hears that nothing comes of it.
    if (!_leave() && isStarting) _column.add(null);
  }

  /// Does not hear the player any more. Whether anything played.
  bool _leave() {
    final playing = _playing;
    if (playing == null) return false;
    _playing = null;
    _column.add(null);
    unawaited(playing.clock.cancel());
    return true;
  }

  void _hear(Duration clock) {
    final playing = _playing;
    if (playing == null) return;
    final heard = playing.heard = _framesOf(clock, playing.rate);
    _plan(playing);
    final passes = playing.passes;
    final index = passes.lastIndexWhere((pass) => pass.clock <= heard);
    final pass = passes[index];
    if (index == passes.length - 1 && heard >= pass.end) {
      return unawaited(_end());
    }
    passes.removeRange(0, index);
    _column.add(_columnAt(pass.edit, pass.frameAt(heard)));
    if (playing.wanted != null) {
      // Without a file that is not there, it goes on as it was.
      _handOver(playing).onError<EditSourceException>((_, _) {}).ignore();
    }
  }

  /// Gives the player the voices that are soon to be heard.
  void _plan(_Playing playing) {
    final soon = playing.heard + _framesOf(_horizon, playing.rate);
    while (playing.passes.last.end < soon) {
      final next = playing.passes.last.next();
      if (next == null) break;
      playing.passes.add(next);
    }
    for (final _Pass(:voices) in playing.passes) {
      for (final voice in _dueIn(voices, until: soon)) {
        final source = playing.sources[voice.path];
        if (source == null) {
          // It is planned once its piece is open.
          unawaited(_openPiece(playing, voice.path));
          continue;
        }
        voices.remove(voice);
        _player.schedule(source, voice.planned(playing.rate));
        playing.neededUntil.update(
          voice.path,
          (end) => math.max(end, voice.end),
          ifAbsent: () => voice.end,
        );
      }
    }
    // Those that were opened for a change are not planned yet.
    if (!playing.isLoading) _closePieces(playing);
  }

  static List<_Voice> _dueIn(Queue<_Voice> voices, {required int until}) =>
      voices.takeWhile((voice) => voice.at < until).toList();

  Future<void> _openPiece(_Playing playing, String path) async {
    // A broken one is about to be replaced.
    if (_broken.contains(path) || !playing.opening.add(path)) return;
    try {
      final source = await _openFile(path);
      if (playing != _playing) return;
      playing.sources[path] = source;
      _plan(playing);
    } on TakePlayerException {
      _broken.add(path);
      if (playing != _playing) return;
      // Without a file that is not there, it goes on as it was.
      await _choosePieces().onError<EditSourceException>((_, _) {});
    } finally {
      playing.opening.remove(path);
    }
  }

  /// Closes the pieces that were heard, and those of what played before.
  void _closePieces(_Playing playing) => _open.removeWhere((source) {
    final path = source.path;
    if (!path.startsWith('${playing.source.folder}/$remadeFolder/') ||
        (playing.neededUntil[path] ?? 0) > playing.heard) {
      return false;
    }
    playing
      ..neededUntil.remove(path)
      ..sources.remove(path);
    _closing[path] = _player.close(source);
    return true;
  });

  Future<PlayerSource> _openFile(String path) async {
    // The player cannot open one that it is closing.
    await _closing.remove(path);
    final source = await _player.load(path);
    _open.add(source);
    return source;
  }

  /// The files that [edit] plays from, once those are open that the pass is
  /// first heard from that [passOf] makes of them. Null when [run] is over
  /// before that: the files of another take can be the ones that play by then.
  Future<_Files?> _load(
    TakeEdit edit, {
    required int run,
    required _Pass Function(_Files files) passOf,
    bool click = false,
  }) async {
    while (true) {
      final pieces = _pieces;
      final files = await _choose(edit, run: run, click: click);
      if (files == null) return null;
      final isOpen = await _openFirst(files, edit, passOf, run: run);
      if (run != _run) return null;
      // Another piece came, or one of these is broken.
      if (isOpen && pieces == _pieces) return files;
    }
  }

  /// Opens the pieces that are heard first. Whether that could be done.
  Future<bool> _openFirst(
    _Files files,
    TakeEdit edit,
    _Pass Function(_Files files) passOf, {
    required int run,
  }) async {
    if (files.paths.every(files.sources.containsKey)) return true;
    final _Pass(:voices, :clock) = passOf(files);
    final until = clock + _framesOf(_horizon, edit.sampleRate);
    final paths = {
      for (final voice in _dueIn(voices, until: until)) voice.path,
      // The clock needs one to start with, also when silence is first.
      if (!files.wetPaths.any(files.sources.containsKey))
        ?files.wetPaths.firstOrNull,
    };
    for (final path in paths) {
      if (files.sources.containsKey(path)) continue;
      try {
        files.sources[path] = await _openFile(path);
      } on TakePlayerException {
        _broken.add(path);
        return false;
      }
      if (run != _run) return false;
    }
    return true;
  }

  /// Chooses what each track of [edit] sounds from, and opens the files of the
  /// take that are in that.
  Future<_Files?> _choose(
    TakeEdit edit, {
    required int run,
    required bool click,
  }) async {
    final EditSource(:folder, :takeId) = edit.source;
    final sources = <String, PlayerSource>{};
    Future<_Part> open(String path, {int start = 0}) async {
      try {
        final source = sources[path] = await _openFile(path);
        return (
          path: path,
          start: start,
          length: _framesOf(source.length, edit.sampleRate),
        );
      } on TakePlayerException {
        throw EditSourceException(takeId);
      }
    }

    final tracks = <List<_Lane>>[];
    for (final (index, track) in edit.tracks.indexed) {
      final lanes = <_Lane>[];
      for (final dry in [false, if (soundsDry(edit, index)) true]) {
        final shares = sharesOf(edit, index, dry: dry, broken: _broken);
        for (final share in shares.where((share) => share.name != null)) {
          lanes.add(
            _Lane(
              parts: [
                for (final (:path, :start, :length) in share.filesOf(
                  edit,
                  index,
                ))
                  (path: '$folder/$path', start: start, length: length),
              ],
              share: share,
              dry: dry,
              pan: (track.pan + track.remadePan).clamp(-1, 1),
            ),
          );
        }
        final played = shares.where((share) => share.name == null).toList();
        if (played.isEmpty) continue;
        for (final lane in dry ? track.lanes : track.wet) {
          final parts = <_Part>[];
          try {
            if (dry && lane.dry == null) throw EditSourceException(takeId);
            for (final file in dry ? [lane.dry!] : lane.files) {
              if (run != _run) return null;
              final last = parts.lastOrNull;
              final start = last == null ? 0 : last.start + last.length;
              parts.add(await open('$folder/$file', start: start));
            }
          } on EditSourceException {
            // What was muted is silent until its remade sound is here.
            if (dry && track.pedals != null) continue;
            rethrow;
          }
          for (final share in played) {
            lanes.add(
              _Lane(
                parts: parts,
                share: share,
                dry: dry,
                pan: (track.pan + lane.pan).clamp(-1, 1),
              ),
            );
          }
        }
      }
      if (run != _run) return null;
      tracks.add(lanes);
    }
    final clicks = click ? await _clicks(edit) : null;
    if (run != _run) return null;
    if (clicks != null) await open(clicks);
    if (run != _run) return null;
    return _Files(tracks: tracks, clicks: clicks, sources: sources);
  }

  /// Closes what is not of [edit], whose [files] are open.
  void _closeOthers(TakeEdit edit, _Files files) => _open.removeWhere((source) {
    if (source.path.startsWith('${edit.source.folder}/') ||
        source.path == files.clicks) {
      return false;
    }
    unawaited(_player.close(source));
    return true;
  });

  /// The path of a file with the two clicks at the rate of [edit]: the player
  /// has one rate for all.
  Future<String> _clicks(TakeEdit edit) async {
    final rate = edit.sampleRate;
    try {
      return await (_clickFiles[rate] ??= _writeClicks(edit));
    } on EditSourceException {
      _clickFiles.remove(rate)?.ignore();
      rethrow;
    }
  }

  Future<String> _writeClicks(TakeEdit edit) async {
    final EditSource(:takeId) = edit.source;
    try {
      final folder = await _documents.folder('clicks');
      final file = File('$folder/click-${edit.sampleRate}.wav');
      await file.writeAsBytes(_Click.wav(edit.sampleRate));
      return file.path;
    } on DocumentStoreException {
      throw EditSourceException(takeId);
    } on FileSystemException {
      throw EditSourceException(takeId);
    }
  }
}

/// What the player is to go on with. Without a frame it stays where it is.
typedef _Wanted = ({TakeEdit edit, EditLoop? loop, bool click, int? frame});

/// The files of an edit: what each track sounds from, and the clicks. Two are
/// the same when they sound the same.
class _Files extends Equatable {
  const new({
    required this.tracks,
    required this.clicks,
    required this.sources,
  });

  final List<List<_Lane>> tracks;
  final String? clicks;

  /// Those that are open, by path.
  final Map<String, PlayerSource> sources;

  /// All of them but the clicks, also those that are not open.
  Iterable<String> get paths => _pathsOf((_) => true);

  /// Those of [paths] that hold what was not muted.
  Iterable<String> get wetPaths => _pathsOf((lane) => !lane.dry);

  Iterable<String> _pathsOf(bool Function(_Lane lane) which) => tracks
      .expand((lanes) => lanes)
      .where(which)
      .expand((lane) => lane.parts)
      .map((part) => part.path);

  @override
  List<Object?> get props => [tracks, clicks];
}

/// Files that follow each other, and where in the recording they are heard.
class _Lane extends Equatable {
  const new({
    required this.parts,
    required this.share,
    required this.dry,
    required this.pan,
  });

  final List<_Part> parts;
  final SoundShare share;
  final bool dry;
  final double pan;

  @override
  List<Object?> get props => [parts, share, dry, pan];
}

/// A file, and where it is in the recording it is a part of.
typedef _Part = ({String path, int start, int length});

/// What plays now. All places are in frames.
class _Playing {
  new(this.source, this.rate, {required _Pass first, required this.clock})
    : passes = [first],
      sources = {...first.files.sources};

  final EditSource source;
  final int rate;

  /// The one that is heard, and those that are planned after it.
  final List<_Pass> passes;

  /// What tells it where the player is.
  final StreamSubscription<Duration> clock;

  /// What is heard now, on the player's clock.
  int heard = 0;

  /// Where the last change is, on the player's clock.
  int changedAt = 0;

  /// What to go on with, when it is not that yet.
  _Wanted? wanted;

  /// Whether files are opened for a change.
  bool isLoading = false;

  /// The files that are open, by path.
  final Map<String, PlayerSource> sources;

  /// The pieces that are being opened.
  final Set<String> opening = {};

  /// When the last planned voice of each file ends, on the player's clock.
  final Map<String, int> neededUntil = {};
}

/// A stretch of an edit that plays once, from the frame [clock] of the player's
/// clock on.
class _Pass {
  new(
    this.edit,
    this.files, {
    required this.clock,
    required int from,
    this.loop,
    this.click = false,
    int? rise,
  }) {
    final looped = _framesIn(edit, loop);
    final whole = looped ?? (from: 0, to: edit.length);
    _hasNext = looped != null;
    // From outside of a loop it goes to its start.
    _range = from >= whole.from && from < whole.to
        ? (from: from, to: whole.to)
        : (from: _hasNext ? whole.from : whole.to, to: whole.to);
    voices.addAll(
      [..._sounds(rise), ..._clicks()]..sort((a, b) => a.at.compareTo(b.at)),
    );
  }

  final TakeEdit edit;
  final _Files files;
  final int clock;
  final EditLoop? loop;
  final bool click;
  late final bool _hasNext;
  late final FrameRange _range;

  /// The voices that the player does not know yet, the next one first.
  final Queue<_Voice> voices = Queue();

  /// The frame of the clock after it.
  int get end => clock + _range.to - _range.from;

  /// The frame of the edit that is heard at the frame [at] of the clock.
  int frameAt(int at) => math.min(_range.from + at - clock, _range.to);

  /// The next time round of its loop, or null without one.
  _Pass? next() => _hasNext
      ? _Pass(
          edit,
          files,
          clock: end,
          from: edit.startOf(loop!.from),
          loop: loop,
          click: click,
        )
      : null;

  Iterable<_Voice> _sounds(int? rise) sync* {
    for (final (track, lanes) in files.tracks.indexed) {
      final runs = soundsOf(
        edit,
        track,
        within: _range,
        follows: _hasNext,
        rise: rise,
      );
      for (final run in runs) {
        for (final _Lane(:parts, :share, :dry, :pan) in lanes) {
          final heard = dry == run.dry ? share.of(run) : null;
          if (heard == null) continue;
          for (final (:path, :start, :length) in parts) {
            final from = math.max(heard.from, start);
            final to = math.min(heard.from + heard.length, start + length);
            if (from >= to) continue;
            final part = heard.cut(from - heard.from, to - heard.from);
            yield _Voice(
              path: path,
              at: clock + part.at - _range.from,
              from: from - start,
              length: part.length,
              levels: part.levels,
              pan: pan,
            );
          }
        }
      }
    }
  }

  /// A click on each beat, higher on the first of a bar. There are none outside
  /// of the loops.
  Iterable<_Voice> _clicks() sync* {
    final path = files.clicks;
    if (path == null) return;
    var at = 0;
    for (final EditColumn(:length, :roundLength) in edit.columns) {
      final count = edit.bars * edit.beats;
      for (var beat = 0; roundLength != null && beat < count; beat++) {
        final into = beat * roundLength ~/ count;
        final frame = at + into;
        if (into >= length || frame < _range.from || frame >= _range.to) {
          continue;
        }
        final tone = _Click.framesOf(edit.sampleRate);
        yield _Voice(
          path: path,
          at: clock + frame - _range.from,
          from: beat % edit.beats == 0 ? 0 : tone,
          length: tone,
          levels: const [(at: 0, gain: 1)],
          pan: 0,
        );
      }
      at += length;
    }
  }
}

/// A [VoicePlan] in frames.
class _Voice {
  const new({
    required this.path,
    required this.at,
    required this.from,
    required this.length,
    required this.levels,
    required this.pan,
  });

  final String path;
  final int at;
  final int from;
  final int length;
  final List<EditLevel> levels;
  final double pan;

  /// The frame of the clock after it.
  int get end => at + length;

  VoicePlan planned(int rate) => VoicePlan(
    at: _timeOf(at, rate),
    from: _timeOf(from, rate),
    length: _timeOf(length, rate),
    pan: pan,
    levels: [
      for (final (:at, :gain) in levels) VoiceLevel(_timeOf(at, rate), gain),
    ],
  );
}

/// The sound of a click: a high one for the first beat of a bar, and then a
/// lower one.
abstract final class _Click {
  static const List<int> _tones = [1600, 1100];

  /// The frames of each of the two at [rate].
  static int framesOf(int rate) => rate ~/ 20;

  /// Both as a WAV file.
  static Uint8List wav(int rate) => WavCodec.encodeFloat32(
    samples: Float32List.fromList([
      for (final tone in _tones)
        for (var frame = 0; frame < framesOf(rate); frame++)
          math.sin(2 * math.pi * tone * frame / rate) *
              math.exp(-150 * frame / rate) /
              2,
    ]),
    sampleRate: rate,
    channels: 1,
  );
}

/// The frames of the columns in [loop], or null when it has none.
FrameRange? _framesIn(TakeEdit edit, EditLoop? loop) {
  if (loop == null) return null;
  final from = edit.startOf(loop.from);
  final to = edit.startOf(loop.to);
  return from < to ? (from: from, to: to) : null;
}

/// The frame of [edit] that sounds as the [frame] of [before] does. The two
/// differ when a take of one column begins at another place.
int _sameSound(TakeEdit before, TakeEdit edit, int frame) {
  if (before.columns.length != 1 || edit.columns.length != 1) return frame;
  final moved = before.columns.single.start - edit.columns.single.start;
  return (frame + moved).clamp(0, edit.length);
}

/// The frame of [edit] at [column], where 2.5 is the middle of the third one.
int _frameAt(TakeEdit edit, double column) {
  final index = column.floor();
  if (index >= edit.columns.length) return edit.length;
  final into = (column - index) * edit.columns[index].length;
  return edit.startOf(index) + into.round();
}

/// Where in the columns the [frame] of [edit] is.
double _columnAt(TakeEdit edit, int frame) {
  var start = 0;
  for (final (index, EditColumn(:length)) in edit.columns.indexed) {
    if (frame < start + length) return index + (frame - start) / length;
    start += length;
  }
  return edit.columns.length.toDouble();
}

int _framesOf(Duration time, int rate) =>
    (time.inMicroseconds * rate / Duration.microsecondsPerSecond).round();

// One frame lasts longer than a microsecond, so the time names it exactly.
Duration _timeOf(int frames, int rate) => Duration(
  microseconds: (frames * Duration.microsecondsPerSecond / rate).round(),
);
