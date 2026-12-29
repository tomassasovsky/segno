import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:daw_export/daw_export.dart';
import 'package:take_player_client/take_player_client.dart';
import 'package:takes_repository/src/local_take.dart';
import 'package:takes_repository/src/take_file_names.dart';

/// Plays one take of this device at a time.
class TakeListening {
  /// Creates a [TakeListening].
  new(this._player);

  /// How long it takes from silence to the sound at a cut, and back.
  static const _ramp = Duration(milliseconds: 20);

  /// How far ahead a new balance is planned while it plays. No other one is
  /// planned until it is heard: each opens every file again.
  static const _ahead = Duration(milliseconds: 150);

  final TakePlayer _player;
  final StreamController<Duration?> _position = StreamController.broadcast(
    sync: true,
  );

  // The files that are open, for as long as one take is listened to.
  final Set<PlayerSource> _sources = {};

  // Counts what starts and stops: whoever finds another number was replaced.
  int _run = 0;

  // The number of the start that still opens its files, or null.
  int? _starting;
  _Playing? _playing;

  /// Where it is in the trim, and null once nothing plays any more.
  Stream<Duration?> get position => _position.stream;

  /// The id of the take that plays, or null.
  String? get playing => _playing?.takeId;

  /// Plays [take] from [from] in its trim.
  ///
  /// Throws: a [TakePlayerException] when it cannot.
  Future<void> start(LocalTake take, {required Duration from}) async {
    final run = await _end();
    final folder = take.folder;
    if (run != _run || folder == null) return;
    _starting = run;
    try {
      await _begin(take, folder, from: from, run: run);
    } finally {
      if (_starting == run) _starting = null;
    }
  }

  Future<void> _begin(
    LocalTake take,
    TakeFolder folder, {
    required Duration from,
    required int run,
  }) async {
    await _player.claim(_lose);
    Duration timeOf(int frame) => Duration(
      microseconds: (frame * Duration.microsecondsPerSecond / folder.sampleRate)
          .round(),
    );
    final trim = take.trim ?? TakeStretch(from: 0, to: folder.frames);
    final parts = await _partsOf(folder, take.balance, run: run);
    if (run != _run) return;

    final playing = _Playing(
      takeId: take.id,
      folder: folder,
      from: from,
      start: timeOf(trim.from) + from,
      end: timeOf(trim.to),
      parts: parts,
      balance: take.balance,
    );
    if (parts.isEmpty || playing.start >= playing.end) {
      return _position.add(null);
    }
    _playing = playing;
    playing.clock = _player.position.listen(_hear);
    if (_plan(playing, at: Duration.zero)) return;
    // Everything is turned down, and the clock starts with the first voice.
    _player.schedule(
      parts.first.source,
      const VoicePlan(
        at: Duration.zero,
        from: Duration.zero,
        length: _ramp,
        levels: [VoiceLevel(Duration.zero, 0)],
      ),
    );
  }

  /// Makes the take that plays as loud as [balance] says.
  Future<void> balance(TakeBalance balance) async {
    final playing = _playing;
    if (playing == null) return;
    playing.balance = balance;
    if (playing.isChanging || playing.heard < playing.changedAt) {
      playing.isLate = true;
      return;
    }
    playing
      ..isChanging = true
      ..isLate = false;
    try {
      playing.parts = await _partsOf(playing.folder, balance, run: _run);
    } on TakePlayerException {
      // What plays goes on as it was.
      return;
    } finally {
      playing.isChanging = false;
    }
    if (playing != _playing) return;
    final at = playing.heard + _ahead;
    playing.changedAt = at;
    _player.endAt(at);
    _plan(playing, at: at);
  }

  /// Stops it.
  Future<void> stop() => _end();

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
    if (!_leave() && isStarting) _position.add(null);
  }

  /// Does not hear the player any more. Whether anything played.
  bool _leave() {
    final playing = _playing;
    if (playing == null) return false;
    _playing = null;
    _position.add(null);
    unawaited(playing.leave());
    return true;
  }

  void _hear(Duration clock) {
    final playing = _playing;
    if (playing == null) return;
    playing.heard = clock;
    if (playing.start + clock >= playing.end) return unawaited(_end());
    _position.add(playing.from + clock);
    if (playing.isLate && clock >= playing.changedAt) {
      unawaited(balance(playing.balance));
    }
  }

  /// Plans [playing] from the moment [at] of the player's clock on. Whether
  /// there is a voice for it.
  bool _plan(_Playing playing, {required Duration at}) {
    var isHeard = false;
    final from = playing.start + at;
    for (final part in playing.parts) {
      final gain = part.gainIn(playing.balance);
      final partEnd = part.start + part.source.length;
      final start = part.start > from ? part.start : from;
      final end = partEnd < playing.end ? partEnd : playing.end;
      final length = end - start;
      if (gain == 0 || length <= Duration.zero) continue;
      isHeard = true;
      // Only a sound that is cut is ramped: the next part of a file goes on
      // where the one before it ends.
      final rises = start > part.start;
      final falls = end < partEnd;
      _player.schedule(
        part.source,
        VoicePlan(
          at: start - playing.start,
          from: start - part.start,
          length: length,
          pan: part.pan,
          levels: length < _ramp * 2
              ? [VoiceLevel(Duration.zero, gain)]
              : [
                  VoiceLevel(Duration.zero, rises ? 0 : gain),
                  if (rises) VoiceLevel(_ramp, gain),
                  if (falls) ...[
                    VoiceLevel(length - _ramp, gain),
                    VoiceLevel(length, 0),
                  ],
                ],
        ),
      );
    }
    return isHeard;
  }

  /// What sounds together as [balance] wants it: the mix as it came out of the
  /// console, or every track and input when it is not to be as it was played.
  /// Some are missing when [run] is over before they are open.
  Future<List<_Part>> _partsOf(
    TakeFolder folder,
    TakeBalance balance, {
    required int run,
  }) async {
    final names = await _namesIn(folder);
    final parts = balance.isAsPlayed || folder.files == TakeFiles.mix
        ? await _load(folder, names.where(TakeFileNames.isMixAudio), run: run)
        : [
            ...await _tracksOf(folder, run: run),
            ...await _inputsOf(folder, names, run: run),
          ];
    // The files of another take can be the ones that play by now.
    if (run != _run) return parts;
    // Those of the take before. The mix of this one stays, for when the balance
    // is as it was again.
    _sources.removeWhere((source) {
      if (source.path.startsWith('${folder.path}/')) return false;
      unawaited(_player.close(source));
      return true;
    });
    return parts;
  }

  Future<List<String>> _namesIn(TakeFolder folder) async {
    try {
      final files = await Directory(folder.path).list().toList();
      return [
        for (final file in files) file.path.substring(folder.path.length + 1),
      ]..sort();
    } on FileSystemException {
      throw TakePlayerException(folder.path);
    }
  }

  Future<List<_Part>> _tracksOf(TakeFolder folder, {required int run}) async {
    final (:stems, :pans) = await Isolate.run(() => _stemsOf(folder.path));
    return [
      for (final (:channel, :lane, :file) in stems)
        ...await _load(
          folder,
          [file],
          run: run,
          pan: pans[(channel, lane)] ?? 0,
          channel: channel,
        ),
    ];
  }

  Future<List<_Part>> _inputsOf(
    TakeFolder folder,
    List<String> names, {
    required int run,
  }) async {
    final inputs = names.map(TakeFileNames.inputOf).nonNulls.toSet();
    return [
      for (final input in inputs)
        ...await _load(
          folder,
          names.where((name) => TakeFileNames.inputOf(name) == input),
          run: run,
          input: input,
        ),
    ];
  }

  /// Opens [names], which follow each other without a gap.
  Future<List<_Part>> _load(
    TakeFolder folder,
    Iterable<String> names, {
    required int run,
    double pan = 0,
    int? channel,
    int? input,
  }) async {
    final parts = <_Part>[];
    var start = Duration.zero;
    for (final name in names) {
      if (run != _run) break;
      final source = await _player.load('${folder.path}/$name');
      _sources.add(source);
      parts.add(
        _Part(
          source: source,
          start: start,
          pan: pan,
          channel: channel,
          input: input,
        ),
      );
      start += source.length;
    }
    return parts;
  }
}

typedef _Stem = ({int channel, int lane, String file});

/// The wet stems of the take at [path] and where each lane is from left to
/// right, which no stem has. Reading its log takes a while.
({List<_Stem> stems, Map<(int, int), double> pans}) _stemsOf(String path) {
  final timeline = TakeTimelineReader.read(path);
  return (
    stems: [
      for (final lane in _lanesIn(File('$path/${TakeFileNames.stemIndex}')))
        if (lane
            case {
              'channel': final int channel,
              'lane': final int lane,
              'wet': final String file,
            }
            when TakeFileNames.isWetStem(file))
          (channel: channel, lane: lane, file: file),
    ],
    pans: {
      for (final track in timeline?.tracks ?? const <TakeTrack>[])
        for (final lane in track.lanes) (track.channel, lane.lane): lane.pan,
    },
  );
}

List<Object?> _lanesIn(File index) {
  try {
    return switch (jsonDecode(index.readAsStringSync())) {
      {'lanes': final List<Object?> lanes} => lanes,
      _ => const [],
    };
  } on FormatException {
    return const [];
  } on FileSystemException {
    return const [];
  }
}

/// A file of a take and where it is in it.
class _Part {
  const new({
    required this.source,
    required this.start,
    required this.pan,
    this.channel,
    this.input,
  });

  final PlayerSource source;
  final Duration start;
  final double pan;

  /// Which looper track or which input it is, or neither for the mix.
  final int? channel;
  final int? input;

  double gainIn(TakeBalance balance) =>
      balance.tracks[channel] ?? balance.inputs[input] ?? 1;
}

/// What plays now.
class _Playing {
  new({
    required this.takeId,
    required this.folder,
    required this.from,
    required this.start,
    required this.end,
    required this.parts,
    required this.balance,
  });

  final String takeId;
  final TakeFolder folder;

  /// Where it began, in the trim.
  final Duration from;

  /// Where it began and where it ends, in the take.
  final Duration start;
  final Duration end;

  List<_Part> parts;
  TakeBalance balance;

  /// What tells it where the player is.
  late final StreamSubscription<Duration> clock;

  /// What is heard now, on the player's clock.
  Duration heard = Duration.zero;

  /// Where the last change of the balance is, on the player's clock.
  Duration changedAt = Duration.zero;

  /// Whether files are opened for a change.
  bool isChanging = false;

  /// Whether the balance changed again since.
  bool isLate = false;

  /// Does not hear the player any more.
  Future<void> leave() => clock.cancel();
}
