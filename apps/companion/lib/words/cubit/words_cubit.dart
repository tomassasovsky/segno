import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion/words/words_follower.dart';
import 'package:companion/words/words_place.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:songs_repository/songs_repository.dart';

part 'words_state.dart';

/// The words of the song that is played. They go with the loops of the
/// console, also after the link to it is lost, and by hand where there is
/// nothing to go with. They never start or silence a track.
class WordsCubit extends Cubit<WordsState> {
  new({required this._console, required this._songs})
    : super(WordsState(clock: _console.clock)) {
    unawaited(_start());
  }

  final ConsoleRepository _console;
  final SongsRepository _songs;
  final List<StreamSubscription<void>> _hearing = [];
  final List<StreamSubscription<void>> _hearingTracks = [];

  SongBook _book = const SongBook();
  PlayingPlace _place = const PlayingPlace();
  Song? _song;
  TransportInfo? _transport;
  RigInfo? _rig;
  final Map<int, TrackInfo> _tracks = {};

  /// Null without a song.
  WordsFollower? _follower;
  Timer? _next;

  int get _now => _console.clock.now;

  Future<void> _start() async {
    try {
      await _songs.load();
    } on SongsException {
      // The tabs tell the player.
    }
    if (isClosed) return;
    _hear(_songs.place, (place) {
      _place = place;
      _sing();
    });
    _hear(_songs.book, (book) {
      _book = book;
      _sing();
    });
    _hear(_console.states, (_) {});
    _hear(_console.clock.changes, (_) {});
    _hear(
      _console.watchValue<TransportInfo>(StateKeys.transport),
      (transport) => _transport = transport,
    );
    _hear(_console.watchValue<RigInfo>(StateKeys.rig), _rigged);
  }

  void _hear<T>(Stream<T> stream, void Function(T value) keep) => _hearing.add(
    stream.listen((value) {
      keep(value);
      _show();
    }),
  );

  void _rigged(RigInfo? rig) {
    final count = rig?.trackCount ?? 0;
    if (count != (_rig?.trackCount ?? 0)) {
      _dropTracks();
      for (var channel = 0; channel < count; channel++) {
        _hearingTracks.add(
          _console.watchValue<TrackInfo>(StateKeys.track(channel)).listen((
            track,
          ) {
            if (track == null) {
              _tracks.remove(channel);
            } else {
              _tracks[channel] = track;
            }
            _show();
          }),
        );
      }
    }
    _rig = rig;
  }

  void _dropTracks() {
    for (final heard in _hearingTracks) {
      unawaited(heard.cancel());
    }
    _hearingTracks.clear();
    _tracks.clear();
  }

  /// The song or the place in it may be another one.
  void _sing() {
    final song = _book.song(_place.songId);
    final before = _song;
    _song = song == null || song.parts.isEmpty ? null : song;
    if (_song == null) {
      _follower = null;
    } else if (_song!.id != before?.id) {
      _follower = WordsFollower(_song!.parts, part: _place.part);
    } else {
      final follower = _follower!..rewrite(_song!.parts);
      // Another page chose a part. While the words are on, they lead.
      if (!follower.isOn && _place.part < _song!.parts.length) {
        follower.goTo(_place.part, now: _now);
      }
    }
  }

  void _show() {
    if (isClosed) return;
    _next?.cancel();
    final now = _now;
    final follower = _follower
      ?..follow(
        _console.clock.loop,
        bars: _bars,
        epoch: _console.clock.epoch,
        now: now,
      );
    final place = follower?.placeAt(now) ?? const WordsPlace();
    final song = _song;
    if (song != null && place.part != _place.part) {
      unawaited(
        _songs.setPlace(
          (kept) => kept.songId == song.id ? kept.atPart(place.part) : kept,
        ),
      );
    }
    final set = _book.inSet;
    final at = set.indexWhere((other) => other.id == song?.id);
    emit(
      WordsState(
        clock: _console.clock,
        isReady: true,
        song: song,
        nextSong: at >= 0 && at + 1 < set.length ? set[at + 1] : null,
        place: place,
        link: _console.state.link,
        hasBars: _bars > 0,
        isCounting: follower?.isCounting ?? false,
        isPlaying: _transport?.playing ?? false,
        canPlay: _transport?.canPlay ?? false,
        tracks: Map.unmodifiable(_tracks),
        size: state.size,
      ),
    );
    if (follower?.changesAfter(now) case final next?) {
      // A timer can be early by less than a millisecond.
      _next = Timer(
        Duration(microseconds: next - now) + const Duration(milliseconds: 1),
        _show,
      );
    }
  }

  /// The bars of the shared loop, or 0 when the tracks do not share one.
  int get _bars => switch (_rig?.mode) {
    null || LooperMode.free || LooperMode.song => 0,
    _ => _transport?.loopBars ?? 0,
  };

  /// Starts the words with the part that shows, and the loops with them when
  /// they stand still.
  void start() {
    if (state.canStart) _startAt(state.place.part);
  }

  void _startAt(int part) {
    final follower = _follower;
    if (follower == null) return;
    follower.start(part, now: _now);
    _show();
    if (!follower.isCounting && state.canPlay) unawaited(_play(follower));
  }

  Future<void> _play(WordsFollower follower) async {
    final answer = await _console.send(const Play());
    if (answer.status == ResultStatus.ok || follower.isCounting) return;
    follower.letGo();
    _show();
  }

  /// Goes to the next part. It does nothing in the last one.
  void next() {
    if (!state.isLastPart) goTo(state.place.part + 1);
  }

  /// Goes to [part], and starts the words when they are off.
  void goTo(int part) {
    if (state.canStart && !state.place.isOn) return _startAt(part);
    _follower?.goTo(part, now: _now);
    _show();
  }

  /// Repeats this part, or goes on.
  void toggleStay() {
    _follower?.stay(on: !state.place.isStaying, now: _now);
    _show();
  }

  /// Ends the words. The loops go on.
  void stop() {
    _follower?.stop();
    _show();
  }

  void smaller() => _resize(-WordsState.sizeStep);

  void bigger() => _resize(WordsState.sizeStep);

  void _resize(double by) => emit(
    state._sized(
      (state.size + by).clamp(WordsState.minSize, WordsState.maxSize),
    ),
  );

  @override
  Future<void> close() async {
    _next?.cancel();
    _dropTracks();
    await Future.wait([for (final heard in _hearing) heard.cancel()]);
    await super.close();
  }
}
