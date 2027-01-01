import 'dart:async';
import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:companion/edit/edit_places.dart';
import 'package:companion/edit/pedals/edit_pedals.dart';
import 'package:companion/edit/pedals/track_boards.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:takes_repository/takes_repository.dart';

/// A track, and the pedals it has.
typedef _Asked = (String place, TrackPedals pedals);

/// A sound of the track at an index.
typedef _Wanted = (int track, String name);

/// Follows an edit whose tracks have changed pedals: asks the console what
/// they sound like, and brings those sounds, what is heard first.
class PedalSounds {
  new({
    required this._takeId,
    required this._takes,
    required this._edits,
    required this._console,
    required this._language,
    required this._onShown,
    required this._onAnswered,
    required this._onPiece,
    required this._onTrouble,
  });

  /// How long the pedals stay as they are before their sound is asked for.
  static const _quiet = Duration(milliseconds: 500);

  /// How long it waits between two questions while a finger turns a control.
  static const _between = Duration(milliseconds: 100);

  /// How long it waits for a console that is there and does not answer.
  static const _again = Duration(seconds: 5);

  final String _takeId;
  final TakesRepository _takes;
  final EditRepository _edits;
  final ConsoleRepository _console;
  final String _language;

  /// There is something new to show.
  final void Function(EditPedals pedals) _onShown;

  /// The console answered: a history may have something to be [named].
  final void Function() _onAnswered;

  /// More of a new sound is here.
  final void Function() _onPiece;

  /// The new sound of a track does not come.
  final void Function(RemadeStep why, int track) _onTrouble;

  StreamSubscription<void>? _links;
  StreamSubscription<void>? _shelves;
  ShelfInfo? _shelf;
  KnownPedals _known = const KnownPedals();

  /// What this device keeps of them.
  KnownPedals? _kept;
  bool _isLinked = false;

  /// Counts the links, for what was asked over one that is gone says nothing
  /// about the one that is there now.
  int _link = 0;
  bool _isReady = false;
  bool _isLoading = false;
  bool _isTelling = false;
  bool _isClosed = false;

  late TakeEdit _edit;
  bool _isHeld = false;
  double _heard = 0;

  /// What the console answered, for as long as the take is open: what was taken
  /// back is there at once.
  final Map<_Asked, TakeBoard> _answers = {};

  /// What the console was told since the link opened, and what it refused.
  final Set<_Asked> _told = {};
  final Set<_Asked> _refused = {};

  List<MissingSound> _missing = const [];
  int _look = 0;
  final Map<_Wanted, _Fetch> _fetches = {};
  Set<_Wanted> _next = const {};

  /// The sounds that do not come, and those whose pedals were told again.
  final Set<String> _failed = {};
  final Set<String> _resent = {};
  Timer? _fetchDelay;
  Timer? _retry;

  /// Begins with [edit], which was just opened.
  Future<void> open(TakeEdit edit) async {
    _edit = edit;
    // Nobody can undo to a sound from before the take was opened.
    final names = await _edits.soundNames(edit);
    if (_isClosed) return;
    final known = await _takes.knownPedals(_takeId);
    if (_isClosed) return;
    await _takes.keepRemade(_takeId, {
      for (final own in names.values) ...own,
      // An older take has these from the start.
      for (final TakeBoard(:sound) in known.taken.values)
        ...?sound?.sound.names,
    });
    if (_isClosed) return;
    _known = _kept = known;
    _show();
    // An older take sounds as it did without the console too.
    _onAnswered();
    _shelves = _console.watchValue<ShelfInfo>(StateKeys.shelf).listen((shelf) {
      _shelf = shelf;
      _show();
    });
    _links = _console.states.listen((_) => _onLink());
    _onLink();
    unawaited(_lookForMissing());
  }

  void _onLink() {
    final isLinked = switch (_console.state.link) {
      // It can be quiet for a moment.
      ConsoleLinkStatus.online => true,
      ConsoleLinkStatus.quiet => _isLinked,
      _ => false,
    };
    if (isLinked == _isLinked) return;
    _isLinked = isLinked;
    _link++;
    if (isLinked) return unawaited(_load());
    _retry?.cancel();
    _fetchDelay?.cancel();
    _next = const {};
    for (final fetch in _fetches.values) {
      fetch.stop();
    }
    _fetches.clear();
    _isReady = _isLoading = _isTelling = false;
    _show();
  }

  /// Asks what pedals the take has, when [isAgain] for one more time.
  Future<void> _load({bool isAgain = false}) async {
    final access = _console.access;
    if (access == null) return;
    final link = _link;
    _isLoading = !isAgain;
    _show();
    final taken = await _takes.pedals(
      _takeId,
      access: access,
      language: _language,
    );
    if (_isClosed || link != _link) return;
    _isLoading = false;
    if (taken == null) return _lock();
    _isReady = true;
    _told.clear();
    _refused.clear();
    _failed.clear();
    _resent.clear();
    _known = KnownPedals(taken: taken, changed: _known.changed);
    for (final MapEntry(key: place, value: board) in taken.entries) {
      final asked = (place, TrackPedals(chains: board.board.chains));
      _told.add(asked);
      _answers[asked] = board;
    }
    _keep();
    _show();
    _onAnswered();
    unawaited(_tell());
    unawaited(_lookForMissing());
  }

  /// The console does not have the take now, or its drive is out.
  void _lock() {
    _isReady = false;
    _tryAgain();
    _show();
  }

  /// What the pedals of [track] are called here, or null when it has none of
  /// its own.
  static _Asked? _askedOf(EditTrack track) => switch (track) {
    EditTrack(:final place?, :final pedals?) => (
      place,
      TrackPedals(chains: pedals.chains),
    ),
    _ => null,
  };

  /// [history] with what the console said that its tracks sound like.
  EditHistory named(EditHistory history) {
    var named = history;
    for (final (index, EditTrack(:place)) in history.edit.tracks.indexed) {
      // The files of an older take leave out what some of its pedals do.
      if (_known.taken[place] case TakeBoard(:final board, :final sound?)) {
        named = named.hearAs(
          index,
          TrackPedals(chains: board.chains, sound: sound.sound),
        );
      }
      final track = named.edit.tracks[index];
      final asked = _askedOf(track);
      if (asked == null) continue;
      // Without a sound it is as it was played, and has no pedals of its own.
      if (_answers[asked] case TakeBoard(:final sound)
          when sound == null || sound.sound != track.pedals!.sound) {
        named = named.nameSound(index, track.pedals!.chains, sound?.sound);
      }
    }
    return named;
  }

  /// Goes on with [edit]. While it [isHeld], a finger is still changing it, and
  /// only what its controls say is asked for.
  void follow(TakeEdit edit, {required bool isHeld}) {
    final before = _edit;
    _edit = edit;
    if (isHeld) {
      _fetchDelay?.cancel();
      _next = const {};
    } else if (_isHeld) {
      // What was refused on the way there is asked for once more, and it says
      // so then.
      _refused.clear();
    }
    _isHeld = isHeld;
    if (!const ListEquality<_Asked?>().equals(
      _allAskedOf(edit),
      _allAskedOf(before),
    )) {
      // Another change, another try.
      _failed.clear();
      _refused.clear();
    }
    for (final track in edit.tracks) {
      final asked = _askedOf(track);
      if (_answers[asked] case final board? when _known.isChanged(track)) {
        _known = _known.withChanged(asked!.$1, asked.$2.chains, board);
      }
    }
    _show();
    unawaited(_tell());
    if (isHeld) return;
    _keep();
    unawaited(_lookForMissing());
  }

  static List<_Asked?> _allAskedOf(TakeEdit edit) =>
      edit.tracks.map(_askedOf).toList();

  /// The player hears [column] of the edit: what is there comes first.
  void hear(double column) {
    _heard = column;
    for (final MapEntry(key: (track, _), value: fetch) in _fetches.entries) {
      fetch.remade.frame = _frameOf(track);
    }
  }

  /// The frame of the take that the track at [track] plays now.
  int _frameOf(int track) => _edit.heardFrame(_heard, track);

  /// Tells the console the pedals that it does not know, one track after the
  /// other.
  Future<void> _tell() async {
    if (_isTelling) return;
    _isTelling = true;
    final link = _link;
    while (_isReady) {
      final asked = _edit.tracks
          .map(_askedOf)
          .nonNulls
          .where((it) => !_told.contains(it) && !_refused.contains(it))
          .firstOrNull;
      final access = _console.access;
      if (asked == null || access == null) break;
      final (place, TrackPedals(:chains)) = asked;
      final TakeBoard? board;
      try {
        board = await _takes.changePedals(
          _takeId,
          access: access,
          track: place,
          chains: chains.asked,
          language: _language,
        );
      } on PedalsRefusedException {
        if (_isClosed || link != _link) return;
        _refused.add(asked);
        if (_isHeld) {
          await Future<void>.delayed(_between);
        } else {
          // It says the same of a take that it does not have any more.
          final taken = await _takes.pedals(
            _takeId,
            access: access,
            language: _language,
          );
          if (_isClosed || link != _link) return;
          if (taken == null) {
            _refused.remove(asked);
            _lock();
            break;
          }
          if (!_isHeld && _refused.contains(asked)) {
            _onTrouble(
              RemadeStep.failed,
              _edit.tracks.indexWhere((track) => track.place == place),
            );
          }
          _show();
        }
        if (_isClosed || link != _link) return;
        continue;
      }
      if (_isClosed || link != _link) return;
      if (board == null) {
        _tryAgain();
        break;
      }
      _told.add(asked);
      _answers[asked] = board;
      // What was taken back since then does not show. A finger is always a
      // little further than the answer.
      if (_isHeld || _edit.tracks.map(_askedOf).contains(asked)) {
        _known = _known.withChanged(place, chains, board);
      }
      _show();
      if (_isHeld) {
        await Future<void>.delayed(_between);
        if (_isClosed || link != _link) return;
      } else {
        _keep();
        _onAnswered();
        // The console may have forgotten a sound that was half here.
        unawaited(_lookForMissing());
      }
    }
    _isTelling = false;
  }

  /// Begins again in a moment, for the console did not answer. The take can be
  /// gone while the link is still there.
  void _tryAgain() {
    _retry?.cancel();
    _retry = Timer(_again, () => _load(isAgain: true));
  }

  void _keep() {
    // What it kept before is not read yet.
    if (_kept == null || _known == _kept) return;
    _kept = _known;
    unawaited(_takes.keepPedals(_takeId, _known));
  }

  /// Looks which sounds are not whole here.
  Future<void> _lookForMissing() async {
    final look = ++_look;
    final hasPedals = _edit.tracks.any((track) => track.pedals != null);
    final missing = hasPedals
        ? await _edits.missingSounds(_edit)
        : const <MissingSound>[];
    if (_isClosed || _isHeld || look != _look) return;
    _missing = missing;
    _show();
    _want();
  }

  /// Gets what is missing, once the pedals stay as they are for a moment, and
  /// stops what nobody needs any more.
  void _want() {
    final wanted = {
      for (final MissingSound(:track, :name) in _missing)
        if (name != null && !_failed.contains(name)) (track, name),
    };
    for (final sound in _fetches.keys.toSet().difference(wanted)) {
      _fetches.remove(sound)!.stop();
    }
    final next = wanted.difference(_fetches.keys.toSet());
    if (!_isReady || const SetEquality<_Wanted>().equals(next, _next)) return;
    _next = next;
    _fetchDelay?.cancel();
    if (next.isEmpty) return;
    _fetchDelay = Timer(_quiet, () {
      _next = const {};
      next.forEach(_fetch);
      _show();
    });
  }

  void _fetch(_Wanted sound) {
    final (track, name) = sound;
    final remade = _takes.fetchRemade(
      _takeId,
      access: _console.access,
      track: _edit.tracks[track].place!,
      name: name,
      frame: _frameOf(track),
    );
    _fetches[sound] = _Fetch(remade)
      ..progress = remade.progress.listen((it) => _onProgress(sound, it));
  }

  void _onProgress(_Wanted sound, RemadeProgress progress) {
    final fetch = _fetches[sound];
    if (fetch == null) return;
    final (track, name) = sound;
    final RemadeProgress(:step, :here) = progress;
    final hasMore = here > fetch.here;
    fetch
      ..step = step
      ..here = here;
    if (step.isLast) _fetches.remove(sound);
    if (hasMore) _onPiece();
    switch (step) {
      case RemadeStep.unknown when _resent.add(name):
        // The console started again, or had too many others since.
        _told.removeWhere(
          (asked) =>
              _answers[asked]?.sound?.sound.names.contains(name) ?? false,
        );
        return unawaited(_tell());
      case RemadeStep.unknown ||
          RemadeStep.failed ||
          RemadeStep.noRoomOnConsole ||
          RemadeStep.noRoomHere:
        final isKnown = _edit.tracks[track].pedals?.sound?.names.any(
          _failed.contains,
        );
        _failed.add(name);
        if (isKnown != true) _onTrouble(step, track);
      case RemadeStep.notConnected:
        if (_isLinked) _tryAgain();
      case RemadeStep.coming || RemadeStep.whole:
        // It can forget this one another time.
        _resent.remove(name);
      case RemadeStep.waiting || RemadeStep.recording:
    }
    _show();
    if (hasMore || step.isLast && step != RemadeStep.notConnected) {
      unawaited(_lookForMissing());
    }
  }

  void _show() {
    if (_isClosed) return;
    _onShown(
      EditPedals(
        known: _known,
        isConnected: _isReady,
        isLoading: _isLoading,
        shelf: _shelf,
        coming: _coming,
      ),
    );
  }

  Map<int, ComingSound> get _coming => {
    for (final (index, EditTrack(:pedals)) in _edit.tracks.indexed)
      index: ?_missingOf(index, pedals),
  };

  ComingSound? _missingOf(int track, TrackPedals? pedals) {
    if (pedals == null || _refused.contains(_askedOf(_edit.tracks[track]))) {
      return null;
    }
    final needsUnmuted = _edit.needsUnmuted(track);
    Set<int> piecesOf(String? name) => {
      for (final missing in _missing)
        // A sound that just got its name was missed without one.
        if (missing.track == track &&
            (missing.name == null || missing.name == name) &&
            !_failed.contains(name))
          ...missing.pieces,
    };
    final sound = pedals.sound;
    final played = piecesOf(sound?.played);
    final unmuted = needsUnmuted ? piecesOf(sound?.unmuted) : const <int>{};
    if (played.isEmpty && unmuted.isEmpty) return null;
    return ComingSound(
      played: played,
      unmuted: unmuted,
      total: math.max(1, _edit.pieceCount) * (needsUnmuted ? 2 : 1),
      isWaiting:
          !_isReady ||
          _fetches.entries.any(
            (entry) =>
                entry.key.$1 == track &&
                entry.value.step == RemadeStep.recording,
          ),
    );
  }

  /// Stops everything. What is here stays.
  Future<void> close() async {
    _isClosed = true;
    _fetchDelay?.cancel();
    _retry?.cancel();
    unawaited(_links?.cancel());
    unawaited(_shelves?.cancel());
    for (final fetch in _fetches.values) {
      fetch.stop();
    }
  }
}

/// A sound on its way.
class _Fetch {
  new(this.remade);

  final RemadeFetch remade;
  late final StreamSubscription<void> progress;
  RemadeStep step = RemadeStep.waiting;
  int here = 0;

  void stop() => unawaited(progress.cancel());
}

extension on RemadeSound {
  List<String> get names => [played, unmuted];
}
