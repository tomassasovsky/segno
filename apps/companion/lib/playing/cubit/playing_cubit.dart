import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:songs_repository/songs_repository.dart';

part 'playing_state.dart';

/// Which song is played, on every page. It follows the session that the console
/// has open, by feet or by another device, and opens the session of the song
/// that the player goes to.
class PlayingCubit extends Cubit<PlayingState> {
  new({required this._console, required this._songs})
    : super(const PlayingState()) {
    unawaited(_start());
  }

  final ConsoleRepository _console;
  final SongsRepository _songs;
  final List<StreamSubscription<void>> _hearing = [];

  SongBook _book = const SongBook();
  PlayingPlace _place = const PlayingPlace();
  SessionsInfo? _sessions;

  /// The session that was followed last. It outlives the link: a console that
  /// comes back with the same one has not moved the player.
  String? _followed;
  bool _hasFollowed = false;

  /// Whether the console has not answered yet to an [OpenSession].
  bool _isOpening = false;

  Song? get _song => _book.song(_place.songId);

  bool get _isOnline => _console.state.link == ConsoleLinkStatus.online;

  /// Whether the console answers, or did a moment ago. The header does not jump
  /// for a pause of a few seconds.
  bool get _isThere => switch (_console.state.link) {
    ConsoleLinkStatus.online ||
    ConsoleLinkStatus.quiet ||
    ConsoleLinkStatus.connecting => true,
    _ => false,
  };

  Future<void> _start() async {
    try {
      await _songs.load();
    } on SongsException {
      // Whoever starts the app tells the player.
    }
    if (isClosed) return;
    // The place before the book, and both before the sessions: a book without
    // its place would look as if no song was chosen, and a session without the
    // book as if no song had it.
    _hear(_songs.place, (place) => _place = place);
    _hear(_songs.book, (book) => _book = book);
    _hear(_console.states, (_) {});
    _hear(
      _console.watchValue<SessionsInfo>(StateKeys.sessions),
      _heardSessions,
    );
  }

  void _hear<T>(Stream<T> stream, void Function(T value) keep) => _hearing.add(
    stream.listen((value) {
      keep(value);
      _show();
    }),
  );

  void _heardSessions(SessionsInfo? sessions) {
    _sessions = sessions;
    if (sessions == null) return;
    unawaited(
      _songs.keepSessionNames({
        for (final SessionItem(:id, :name) in sessions.items) id: name,
      }),
    );
    if (_hasFollowed && sessions.current == _followed) return;
    final isFirst = !_hasFollowed;
    _hasFollowed = true;
    _followed = sessions.current;
    if (sessions.current case final open?) _follow(open, isFirst: isFirst);
  }

  void _follow(String session, {required bool isFirst}) {
    final song = _song;
    if (song?.sessionId == session) return;
    // The app opens where it was left. Only a song that belongs to another
    // session says that the console went on without it.
    if (isFirst && song != null && song.sessionId == null) return;
    if (_songOf(session) case final next?) _goTo(next.id);
  }

  /// A song with [session]: the next one of the set, else an earlier one, else
  /// one that is not in the set.
  Song? _songOf(String session) {
    final set = _book.inSet;
    final after = set.indexWhere((song) => song.id == _place.songId) + 1;
    return [
      ...set.skip(after),
      ...set.take(after),
      ..._book.notInSet,
    ].where((song) => song.sessionId == session).firstOrNull;
  }

  void _goTo(String songId) =>
      unawaited(_songs.setPlace((place) => place.atSong(songId)));

  SessionItem? _session(String? id) =>
      _sessions?.items.where((session) => session.id == id).firstOrNull;

  void _show() {
    if (isClosed) return;
    if (_place.songId == null) {
      final open = _sessions?.current;
      final first =
          (open == null ? null : _songOf(open)) ??
          _book.inSet.firstOrNull ??
          _book.songs.firstOrNull;
      // The new place comes back here.
      if (first != null) return _goTo(first.id);
    }
    final song = _song;
    final set = _book.inSet;
    final at = set.indexWhere((other) => other.id == song?.id);
    final sessions = _isThere ? _sessions : null;
    final open = sessions?.current;
    final isElsewhere =
        song != null &&
        open != null &&
        song.sessionId != open &&
        (song.sessionId != null || _songOf(open) == null);
    emit(
      PlayingState(
        song: song,
        part: _place.part,
        following: open != null && song?.sessionId == open,
        number: at < 0 ? null : at + 1,
        count: set.length,
        previous: at > 0 ? set[at - 1] : null,
        next: at >= 0 && at + 1 < set.length ? set[at + 1] : null,
        sessionName: sessions?.currentName ?? _session(open)?.name,
        isElsewhere: isElsewhere,
        offer:
            sessions == null ||
                sessions.status == SessionsStatus.working ||
                song?.sessionId == open
            ? null
            : _session(song?.sessionId),
        question: state.question,
      ),
    );
  }

  /// Goes to the next song of the set, and opens its session.
  void next() => _moveTo(state.next);

  /// Goes to the song before in the set, and opens its session.
  void previous() => _moveTo(state.previous);

  void _moveTo(Song? song) {
    if (song == null || _isOpening) return;
    final session = _session(song.sessionId);
    // The words go on without a console, and without a session.
    if (!_isOnline || session == null || session.id == _sessions?.current) {
      return _goTo(song.id);
    }
    unawaited(_open(session, songId: song.id));
  }

  /// Opens the session of the song.
  void openOffer() {
    if (state.offer case final session? when !_isOpening) {
      unawaited(_open(session));
    }
  }

  /// The player answers the question with yes.
  void openAnyway() {
    final question = state.question;
    if (question == null || _isOpening) return;
    unawaited(
      _open(question.session, songId: question.songId, interrupt: true),
    );
  }

  /// The player answers the question with no.
  void dropQuestion() => emit(state._asking(null));

  Future<void> _open(
    SessionItem session, {
    String? songId,
    bool interrupt = false,
  }) async {
    _isOpening = true;
    // The same question can come twice.
    dropQuestion();
    final answer = await _console.send(
      OpenSession(session.id, interrupt: interrupt),
    );
    _isOpening = false;
    if (isClosed) return;
    if (answer.status == ResultStatus.ok) {
      if (songId != null) _goTo(songId);
    } else if (answer.reason == CommandReason.wouldInterrupt) {
      emit(
        state._asking(
          SessionQuestion(
            session: session,
            endsRecording: _isRecording,
            songId: songId,
          ),
        ),
      );
    }
  }

  bool get _isRecording {
    final rig = _console.value<RigInfo>(StateKeys.rig);
    final transport = _console.value<TransportInfo>(StateKeys.transport);
    if (rig == null || rig.takeArmed) return true;
    // With no music to stop, a recording waits for its first note.
    if (transport == null || !transport.playing) return true;
    return Iterable<int>.generate(rig.trackCount)
        .map((channel) => _console.value<TrackInfo>(StateKeys.track(channel)))
        .any(
          (track) =>
              track?.state == TrackState.recording ||
              track?.state == TrackState.overdubbing,
        );
  }

  @override
  Future<void> close() async {
    await Future.wait([for (final heard in _hearing) heard.cancel()]);
    await super.close();
  }
}
