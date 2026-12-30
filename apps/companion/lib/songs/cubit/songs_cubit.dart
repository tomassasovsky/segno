import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:songs_repository/songs_repository.dart';

part 'songs_state.dart';

/// What of a song is typed.
enum SongField { name, partName, words }

/// What the player types, until it is kept.
class const _Draft({
  required final String songId,
  required final int part,
  required final SongField field,
  required final String text,

  /// The name in place of an empty one.
  required final String orElse,
}) {
  bool isFor(String songId, int part, SongField field) =>
      this.songId == songId && this.part == part && this.field == field;

  SongBook into(SongBook book) => _write(book, text);

  /// As it is kept: a name has no space around it, and is never empty.
  SongBook finished(SongBook book) {
    if (field == SongField.words) return into(book);
    final name = text.trim();
    return _write(book, name.isEmpty ? orElse : name);
  }

  SongBook _write(SongBook book, String text) {
    final song = book.song(songId);
    if (song == null || part >= song.parts.length) return book;
    return book.withSong(switch (field) {
      SongField.name => song.copyWith(name: text),
      SongField.partName => song.withPart(
        part,
        song.parts[part].copyWith(name: text),
      ),
      SongField.words => song.withPart(
        part,
        song.parts[part].copyWith(words: text),
      ),
    });
  }
}

/// Plans the songs and the set. All of it is on this device: the console only
/// says which sessions it has, and what its tracks are called.
class SongsCubit extends Cubit<SongsState> {
  new({required this._songs, required this._console})
    : super(const SongsState()) {
    unawaited(_start());
  }

  /// The tempo a new song has, and where the steps start without one.
  static const double _firstBpm = 100;

  /// The range the console takes.
  static const double minBpm = 30;
  static const double maxBpm = 300;

  static const int _firstBars = 4;

  final SongsRepository _songs;
  final ConsoleRepository _console;
  final List<StreamSubscription<void>> _hearing = [];

  bool _isReady = false;
  SongBook _book = const SongBook();
  PlayingPlace _place = const PlayingPlace();
  bool _canUndo = false;
  _Draft? _draft;

  /// The open song. The player chose it here, or it was the one that is played
  /// when the page opened. It does not follow the console after that: a foot
  /// on another session would take the song away under the player's hands.
  String? _songId;
  int _part = 0;

  int _trackCount = SongsState._drawnTracks;
  final Map<int, String> _trackNames = {};
  int _heardTracks = 0;
  SessionsInfo? _sessions;

  Future<void> _start() async {
    try {
      await _songs.load();
    } on SongsException {
      // Whoever starts the app tells the player.
    }
    if (isClosed) return;
    // The place goes first: the book opens a song by it.
    _hear(_songs.place, (place) => _place = place);
    _hear(_songs.canUndo, (canUndo) => _canUndo = canUndo);
    _hear(_console.watchValue<SessionsInfo>(StateKeys.sessions), (sessions) {
      _sessions = sessions;
    });
    _hear(_console.watchValue<RigInfo>(StateKeys.rig), (rig) {
      _trackCount = rig?.trackCount ?? _trackCount;
      _hearTracks();
    });
    _hear(_songs.book, (book) {
      _book = book;
      _isReady = true;
    });
  }

  void _hearTracks() {
    for (; _heardTracks < _trackCount; _heardTracks++) {
      final channel = _heardTracks;
      _hear(_console.watchValue<TrackInfo>(StateKeys.track(channel)), (track) {
        if (track == null) {
          _trackNames.remove(channel);
        } else {
          _trackNames[channel] = track.name;
        }
      });
    }
  }

  void _hear<T>(Stream<T> stream, void Function(T value) keep) => _hearing.add(
    stream.listen((value) {
      keep(value);
      _show();
    }),
  );

  void _show() {
    if (isClosed || !_isReady) return;
    final book = _draft?.into(_book) ?? _book;
    final song =
        book.song(_songId) ??
        book.song(_place.songId) ??
        book.inSet.firstOrNull ??
        book.songs.firstOrNull;
    if (song?.id != _songId) {
      _songId = song?.id;
      _part = 0;
    }
    // An undo can take the chosen part away.
    if (song != null) _part = _part.clamp(0, song.parts.length - 1);
    emit(
      SongsState(
        isReady: true,
        book: book,
        song: song,
        part: _part,
        canUndo: _canUndo || book != _book,
        trackCount: _trackCount,
        trackNames: Map.of(_trackNames),
        sessions: _sessions,
      ),
    );
  }

  /// Opens the song [id], here and on the pages that are played with.
  void open(String id) {
    commit();
    _songId = id;
    _part = 0;
    unawaited(_songs.setPlace((place) => place.atSong(id)));
    _show();
  }

  /// Chooses the part at [index].
  void openPart(int index) {
    commit();
    _part = index;
    _show();
  }

  /// The player types: [text] is all that [field] holds now. It shows at once,
  /// and one go at a field is one step to undo. A name that is left empty
  /// becomes [orElse].
  void type(SongField field, String text, {String orElse = ''}) {
    final songId = _songId;
    if (songId == null) return;
    if (!(_draft?.isFor(songId, _part, field) ?? true)) commit();
    _draft = _Draft(
      songId: songId,
      part: _part,
      field: field,
      text: text,
      orElse: orElse,
    );
    _show();
  }

  /// The player is done with a field, or may not come back to it. Everything
  /// else that changes the songs does this first.
  void commit() {
    final draft = _draft;
    if (draft == null) return;
    _draft = null;
    _change(draft.finished);
  }

  void _edit(SongBook Function(SongBook book) edit) {
    commit();
    _change(edit);
  }

  void _change(SongBook Function(SongBook book) edit) {
    // The repository says it a moment later. Until then the old text would be
    // back in a field.
    _book = edit(_book);
    unawaited(_songs.change(edit));
    _show();
  }

  void _editSong(Song Function(Song song) edit) {
    final id = _songId;
    if (id == null) return;
    _edit((book) {
      final song = book.song(id);
      return song == null ? book : book.withSong(edit(song));
    });
  }

  void _editPart(SongPart Function(SongPart part) edit) {
    final index = _part;
    _editSong((song) => song.withPart(index, edit(song.parts[index])));
  }

  /// Takes back the last change, or what is being typed.
  void undo() {
    final isTyping = state.book != _book;
    final before = _book;
    commit();
    // What was typed can come to nothing, such as a space after a name. The
    // step before it is not meant then.
    if (isTyping && _book == before) return;
    unawaited(_songs.undo());
  }

  void renameSet(String name) => _edit((book) => book.copyWith(setName: name));

  /// Moves the song [id] to [index] in the set.
  void moveInSet(String id, int index) =>
      _edit((book) => book.withInSet(id, to: index));

  void addToSet(String id) => _edit((book) => book.withInSet(id));

  void takeOutOfSet(String id) => _edit(
    (book) => book.copyWith(
      order: [
        for (final other in book.order)
          if (other != id) other,
      ],
    ),
  );

  /// Deletes the song [id].
  void delete(String id) => _edit((book) => book.withoutSong(id));

  /// Makes a song with a [verse] and a [chorus], at the end of the set, and
  /// opens it.
  void makeSong(String name, {required String verse, required String chorus}) {
    commit();
    final id = _book.freeSongId;
    final song = Song(
      id: id,
      name: name,
      bpm: _firstBpm,
      parts: [
        SongPart(name: verse, bars: _firstBars, tracks: const {0, 1}),
        SongPart(name: chorus, bars: _firstBars, tracks: const {0, 1, 2, 3}),
      ],
    );
    _change((book) => book.withSong(song).withInSet(id));
    open(id);
  }

  void slower() => _stepBpm(-1);

  void faster() => _stepBpm(1);

  void _stepBpm(int step) => _editSong(
    (song) => song.copyWith(
      bpm: switch (song.bpm) {
        null => _firstBpm,
        final bpm => (bpm.roundToDouble() + step).clamp(minBpm, maxBpm),
      },
    ),
  );

  /// Makes the open song belong to [session], and takes over its tempo. Null
  /// makes it belong to none.
  void linkTo(SessionItem? session) => _editSong(
    (song) => session == null
        ? song.unlinked()
        : song
              .linkedTo(session.id, name: session.name)
              .copyWith(bpm: session.bpm > 0 ? session.bpm : null),
  );

  /// Lets the track at [channel] play in the part at [index], or not, and
  /// chooses that part.
  void switchTrack(int index, int channel) {
    commit();
    _part = index;
    _editPart((part) => part.withTrackSwitched(channel));
  }

  /// Adds a part called [name] at the end, with the tracks of the last one.
  void addPart(String name) {
    commit();
    final song = _book.song(_songId);
    if (song == null) return;
    _part = song.parts.length;
    _editSong(
      (song) => song.copyWith(
        parts: [
          ...song.parts,
          SongPart(
            name: name,
            bars: _firstBars,
            tracks: song.parts.last.tracks,
          ),
        ],
      ),
    );
  }

  void shorter() => _stepBars(-1);

  void longer() => _stepBars(1);

  void _stepBars(int step) => _editPart(
    (part) =>
        part.copyWith(bars: (part.bars + step).clamp(1, SongBook.maxBars)),
  );

  void movePartEarlier() => _movePart(_part - 1);

  void movePartLater() => _movePart(_part + 1);

  void _movePart(int to) {
    commit();
    final from = _part;
    _part = to;
    _editSong((song) => song.withPartMoved(from, to));
  }

  /// Puts the chosen part once more after itself, and chooses the copy.
  void copyPart() {
    commit();
    final from = _part++;
    _editSong((song) => song.withPartCopied(from));
  }

  void removePart() {
    commit();
    final index = _part;
    if (_part > 0) _part--;
    _editSong((song) => song.withoutPart(index));
  }

  @override
  Future<void> close() async {
    commit();
    await Future.wait([for (final heard in _hearing) heard.cancel()]);
    await super.close();
  }
}
