import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:session_repository/session_repository.dart';

part 'setlists_state.dart';

/// The setlists (SEG-309): keeps them, and plays one.
///
/// While a set is played, Next song and Previous song open the song beside the
/// one now. While a loop plays or records the song waits, and opens when they
/// have all stopped; the same press again takes it back.
///
/// The sessions open through `SessionCubit`, which hears an [OpenSongCommand].
/// How that went comes back through [followSessions]: the app hands over the
/// session layer's state, since a cubit never reads a cubit.
class SetlistsCubit({
  required final SessionRepository _sessions,
  required final LooperRepository _looper,
  required final LogSink _log,
}) extends Cubit<SetlistsState> {
  /// Creates a [SetlistsCubit]; [load] reads the setlists.
  this : super(const SetlistsState()) {
    _commandSub = _sessions.controls.setlistCommands.listen(
      (command) => switch (command) {
        NextSongCommand() => step(1),
        PreviousSongCommand() => step(-1),
        GoToSongCommand(:final id) => goTo(id),
      },
    );
    _looperSub = _looper.looperState.listen(_onLooper);
  }

  late final StreamSubscription<SetlistCommand> _commandSub;
  late final StreamSubscription<LooperState> _looperSub;

  /// The reads and writes of the file, one after another.
  Future<void> _files = Future<void>.value();

  /// What the file holds, or null while it was never read.
  SavedSetlists? _stored;

  /// The writes that have not started yet.
  int _writes = 0;

  /// How many session actions had failed when [SetlistsState.opening] was
  /// asked for.
  int _failuresAtOpen = 0;

  // The session layer as [followSessions] last had it.
  SessionId? _open;
  Set<SessionId>? _known;
  bool _working = false;
  int _failures = 0;

  /// Reads the setlists.
  Future<void> load() => _files = _files.then((_) => _read());

  Future<void> _read({bool saveFailed = false}) async {
    try {
      final saved = _stored = await _sessions.readSetlists();
      if (isClosed) return;
      // A change made meanwhile is shown and is written after this: what was
      // read is from before it.
      if (_writes > 0) {
        unawaited(load());
        return;
      }
      _emit(saved: saved, saveFailed: saveFailed);
    } on Object catch (error, stack) {
      _log.error('setlists: not read', error: error, stack: stack);
      if (isClosed || !saveFailed || _writes > 0) return;
      _emit(saved: _stored ?? const SavedSetlists(), saveFailed: true);
    }
  }

  // ---- the setlists ----

  /// Adds an empty setlist named [name], last.
  Future<void> create(String name) {
    final numbers = [
      for (final setlist in state.setlists)
        ?int.tryParse(setlist.id.split('-').last),
    ];
    return _change([
      ...state.setlists,
      Setlist(id: 'setlist-${numbers.fold(0, _max) + 1}', name: name),
    ]);
  }

  static int _max(int a, int b) => a > b ? a : b;

  /// Names the setlist [id] again.
  Future<void> rename(String id, String name) =>
      _edit(id, (setlist) => setlist.copyWith(name: name));

  /// Adds a copy of the setlist [id] named [name], last.
  Future<void> duplicate(String id, String name) async {
    final songs = state.saved[id]?.songs;
    if (songs == null) return;
    final copied = create(name);
    await copied;
    if (isClosed || state.saveFailed) return;
    await _edit(
      state.setlists.last.id,
      (setlist) => setlist.copyWith(songs: songs),
    );
  }

  /// Deletes the setlist [id]. Its sessions stay. A set played from it ends.
  Future<void> delete(String id) => _change([
    for (final setlist in state.setlists)
      if (setlist.id != id) setlist,
  ]);

  /// Adds [sessions] to the end of the setlist [id], less the ones it has.
  Future<void> addSongs(String id, List<SessionId> sessions) => _edit(
    id,
    (setlist) => setlist.copyWith(
      songs: [
        ...setlist.songs,
        for (final session in sessions)
          if (setlist.indexOf(session) < 0) SetlistSong(session: session),
      ],
    ),
  );

  /// Takes [session] out of the setlist [id]. The song now stays while its set
  /// is played.
  Future<void> removeSong(String id, SessionId session) async {
    if (state.saved.playing == SetlistPosition(setlist: id, song: session)) {
      return;
    }
    await _edit(
      id,
      (setlist) => setlist.copyWith(
        songs: [
          for (final song in setlist.songs)
            if (song.session != session) song,
        ],
      ),
    );
  }

  /// Moves [session] to the place [to] of the setlist [id].
  Future<void> moveSong(String id, SessionId session, int to) =>
      _edit(id, (setlist) {
        final from = setlist.indexOf(session);
        if (from < 0) return setlist;
        final songs = [...setlist.songs];
        final song = songs.removeAt(from);
        return setlist.copyWith(
          songs: songs..insert(to.clamp(0, songs.length), song),
        );
      });

  /// Has [session] start with its saved loops, or with empty tracks.
  Future<void> startWith(
    String id,
    SessionId session, {
    required bool savedLoops,
  }) => _edit(
    id,
    (setlist) => setlist.copyWith(
      songs: [
        for (final song in setlist.songs)
          if (song.session == session)
            song.startingWith(savedLoops: savedLoops)
          else
            song,
      ],
    ),
  );

  Future<void> _edit(String id, Setlist Function(Setlist setlist) edit) =>
      _change([
        for (final setlist in state.setlists)
          if (setlist.id == id) edit(setlist) else setlist,
      ]);

  /// Shows [setlists] at once and writes them. A set whose setlist or song is
  /// gone ends.
  Future<void> _change(List<Setlist> setlists) {
    final playing = state.saved.playing;
    final kept = SavedSetlists(setlists: setlists);
    return _write(
      playing != null &&
              (kept[playing.setlist]?.indexOf(playing.song) ?? -1) >= 0
          ? SavedSetlists(setlists: setlists, playing: playing)
          : kept,
    );
  }

  Future<void> _write(SavedSetlists saved) {
    if (saved == state.saved) return Future<void>.value();
    _emit(saved: saved);
    _writes++;
    return _files = _files.then((_) async {
      _writes--;
      try {
        // The file may hold setlists this change was made without.
        if (_stored == null) throw StateError('the setlists were never read');
        await _sessions.writeSetlists(saved);
        _stored = saved;
      } on Object catch (error, stack) {
        _log.error('setlists: not written', error: error, stack: stack);
        await _read(saveFailed: true);
      }
    });
  }

  /// Emits [saved], with the waiting song and the one being opened only while
  /// their setlists still have them.
  void _emit({required SavedSetlists saved, bool saveFailed = false}) {
    final waiting = state.waiting;
    final opening = state.opening;
    final playing = saved[saved.playing?.setlist];
    emit(
      SetlistsState(
        saved: saved,
        waiting: waiting != null && (playing?.indexOf(waiting) ?? -1) >= 0
            ? waiting
            : null,
        opening:
            opening != null &&
                (saved[opening.setlist]?.indexOf(opening.song) ?? -1) >= 0
            ? opening
            : null,
        saveFailed: saveFailed,
      ),
    );
  }

  // ---- playing one ----

  /// Starts the setlist [id] at [song], or at its first song, which opens now.
  void start(String id, {SessionId? song}) {
    final songs = state.saved[id]?.songs ?? const [];
    final first = song ?? songs.firstOrNull?.session;
    if (first != null) _ask(SetlistPosition(setlist: id, song: first));
  }

  /// Ends the set. The song that is open, or being opened, stays open.
  Future<void> end() {
    emit(SetlistsState(saved: state.saved));
    return _write(SavedSetlists(setlists: state.setlists));
  }

  /// Takes a waiting song back, for loops that are stopped to shut down.
  void stopWaiting() {
    if (state.waiting != null) _wait(null);
  }

  /// Opens [song] of the set being played now, whether loops play or not.
  void goTo(SessionId song) {
    if (state.saved.playing case final playing?) {
      _ask(SetlistPosition(setlist: playing.setlist, song: song));
    }
  }

  /// Opens the song [by] from the one now: at once, or when the loops stop.
  /// The same step again takes a waiting song back.
  void step(int by) {
    final target = state.songBy(by)?.session;
    if (target == null || state.opening != null) return;
    if (_idle(_looper.state)) {
      goTo(target);
      return;
    }
    _wait(state.waiting == target ? null : target);
  }

  void _wait(SessionId? song) => emit(
    SetlistsState(saved: state.saved, waiting: song, opening: state.opening),
  );

  void _onLooper(LooperState _) {
    final waiting = state.waiting;
    // A session that is being opened stops the loops too. The state now is
    // read: the one in the event may be from before the loops started.
    if (waiting != null && !_working && _idle(_looper.state)) goTo(waiting);
  }

  /// Whether every loop has stopped, and none is about to start.
  static bool _idle(LooperState looper) => !looper.tracks.any(
    (track) =>
        track.state == TrackState.playing ||
        track.isCapturing ||
        track.pending ||
        track.pendingLaunch != null,
  );

  void _ask(SetlistPosition position) {
    final setlist = state.saved[position.setlist];
    final song = setlist?.songs
        .where((song) => song.session == position.song)
        .firstOrNull;
    if (setlist == null || song == null || state.opening != null) return;
    _failuresAtOpen = _failures;
    emit(SetlistsState(saved: state.saved, opening: position));
    _sessions.controls.command(
      OpenSongCommand(
        song.session,
        setlist: setlist.name,
        savedLoops: song.savedLoops,
      ),
    );
  }

  /// Follows the session layer: the [open] session, the [sessions] there are,
  /// whether an action is [working], whether the last one [opened] a session,
  /// and how many have failed.
  ///
  /// An asked song that opened is the song now. So is a song of the set that
  /// was opened from the Library. One that did not open leaves the set where
  /// it was, and another session that opened takes a waiting song's place.
  void followSessions({
    required SessionId? open,
    required Set<SessionId> sessions,
    required bool working,
    required bool opened,
    required int failures,
  }) {
    if (isClosed) return;
    final replaced = opened && open != _open;
    final known = _known;
    _known = sessions;
    _working = working;
    _failures = failures;
    if (known != null && !sessions.containsAll(known)) {
      // A deleted session leaves its setlists.
      unawaited(load());
    }
    if (working) return;
    _open = open;
    if (state.opening case final asked?) {
      final done = opened && open == asked.song;
      if (!done && failures == _failuresAtOpen) return;
      emit(SetlistsState(saved: state.saved));
      if (done) _play(asked);
      return;
    }
    if (replaced && state.waiting != null) _wait(null);
    if (state.waiting case final waiting? when _idle(_looper.state)) {
      goTo(waiting);
      return;
    }
    final playing = state.saved.playing;
    if (playing == null || open == null) return;
    if ((state.playing?.indexOf(open) ?? -1) < 0) return;
    _play(SetlistPosition(setlist: playing.setlist, song: open));
  }

  void _play(SetlistPosition position) => unawaited(
    _write(SavedSetlists(setlists: state.setlists, playing: position)),
  );

  @override
  Future<void> close() async {
    await _commandSub.cancel();
    await _looperSub.cancel();
    await _files;
    return await super.close();
  }
}
