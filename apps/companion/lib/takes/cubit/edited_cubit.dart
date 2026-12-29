import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion/edit/edit_places.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:takes_repository/takes_repository.dart';

part 'edited_state.dart';

/// Shows and plays what the player made of one take in Edit, and changes how
/// loud its tracks are. It stops when it is closed.
class EditedCubit extends Cubit<EditedState> {
  new({required this._takes, required this._edits, required this._takeId})
    : super(const EditedState()) {
    _hearing = [_takes.local.listen(_found), _edits.column.listen(_heard)];
  }

  final TakesRepository _takes;
  final EditRepository _edits;
  final String _takeId;
  late final List<StreamSubscription<void>> _hearing;
  TakeFolder? _folder;

  // Whether a finger is on a fader.
  bool _isTurning = false;

  // The levels that are not saved yet, by track. Whatever edit is read has
  // them too.
  final Map<int, double> _levels = {};

  // The read that goes on, and whether the edit can be another one since it
  // began.
  Future<void>? _reading;
  bool _isStale = false;

  bool _isDrawing = false;

  // The tracks that could not be drawn since the last refresh.
  Set<int> _undrawable = {};

  void _found(List<LocalTake> local) {
    final folder = local
        .where((take) => take.id == _takeId)
        .firstOrNull
        ?.folder;
    if (folder == _folder) return;
    _folder = folder;
    unawaited(refresh());
  }

  /// Reads the edit again: Edit covers this page and says nothing.
  Future<void> refresh() async {
    _isStale = true;
    _undrawable = {};
    if (_reading case final reading?) {
      await reading;
    } else {
      final done = Completer<void>();
      _reading = done.future;
      while (_isStale) {
        _isStale = false;
        await _read();
      }
      _reading = null;
      done.complete();
    }
    await _draw();
  }

  Future<void> _read() async {
    final folder = _folder;
    if (folder?.files != TakeFiles.everyTrack) return _show(null);
    try {
      _show(
        await _edits.open(EditSource(takeId: _takeId, folder: folder!.path)),
      );
    } on EditDocumentException {
      _show(null, trouble: EditedTrouble.unread);
    }
  }

  void _show(TakeEdit? read, {EditedTrouble? trouble}) {
    if (isClosed) return;
    if (read == null) {
      _levels.clear();
      unawaited(stop());
    }
    final edit = _levels.entries.fold(
      read,
      (edit, turned) => edit?.mixTrack(turned.key, level: turned.value),
    );
    final EditedState(edit: before, :isChosen, :dry, :isPlaying, :position) =
        state;
    // Said once: the next time there is none, which is no trouble.
    if (edit == before && trouble == null) return;
    emit(
      EditedState(
        edit: edit,
        isChosen: isChosen,
        dry: dry,
        isPlaying: isPlaying,
        // Where it was stopped is somewhere else now.
        position: edit?.length == before?.length ? position : Duration.zero,
        trouble: trouble,
      ),
    );
  }

  /// Draws the pictures that are not there yet, one after the other: each reads
  /// a whole recording.
  Future<void> _draw() async {
    if (_isDrawing) return;
    _isDrawing = true;
    while (!isClosed) {
      final EditedState(:edit, :dry) = state;
      if (edit == null) break;
      final undrawable = _undrawable;
      final track = Iterable<int>.generate(edit.tracks.length)
          .where(
            (track) =>
                !dry.containsKey(track) &&
                !undrawable.contains(track) &&
                edit.columns.any(
                  (column) => column.cells[track].on && column.cells[track].dry,
                ),
          )
          .firstOrNull;
      if (track == null) break;
      try {
        final picture = await _edits.picture(edit, track: track, dry: true);
        if (isClosed) break;
        emit(state._with(dry: {...state.dry, track: picture}));
      } on EditSourceException {
        // It is drawn without them, until a refresh.
        undrawable.add(track);
      }
    }
    _isDrawing = false;
  }

  /// Shows the edit, or the take as it was played.
  Future<void> choose({required bool edited}) async {
    if (edited == state.isChosen) return;
    emit(state._with(isChosen: edited));
    await stop();
  }

  /// Plays the edit from [from].
  Future<void> play({Duration from = Duration.zero}) async {
    final edit = state.edit;
    if (edit == null) return;
    // The take as it was played has the same player.
    await _takes.pause();
    if (isClosed) return;
    emit(state._with(isPlaying: true, position: from, trouble: () => null));
    try {
      await _edits.play(
        edit,
        fromColumn: edit.columnAt(
          from.inMicroseconds *
              edit.sampleRate ~/
              Duration.microsecondsPerSecond,
        ),
      );
    } on EditSourceException {
      if (isClosed) return;
      emit(state._with(isPlaying: false, trouble: () => EditedTrouble.noFile));
    }
  }

  /// Stops it. It goes on from here the next time.
  Future<void> stop() async {
    if (!state.isPlaying) return;
    emit(state._with(isPlaying: false));
    await _edits.stop();
  }

  void _heard(double? column) {
    // Edit has the same player.
    if (!state.isPlaying) return;
    final edit = state.edit!;
    emit(
      column == null
          ? state._with(isPlaying: false, position: Duration.zero)
          : state._with(position: edit.timeOf(edit.frameAt(column))),
    );
  }

  /// Makes the track at [track] as loud as [level] says, until [release] keeps
  /// it. It is heard at once.
  void turn(int track, double level) {
    final edit = state.edit;
    if (edit == null) return;
    _isTurning = true;
    _levels[track] = level;
    final turned = edit.mixTrack(track, level: level);
    emit(state._with(edit: turned));
    if (!state.isPlaying) return;
    _edits.change(turned).onError<EditSourceException>((_, _) {
      // It goes on as it was.
    }).ignore();
  }

  /// The finger is lifted.
  Future<void> release() async {
    if (!_isTurning) return;
    _isTurning = false;
    // The edit that is read can be newer than the one on the fader.
    while (_reading != null) {
      await _reading;
    }
    final edit = state.edit;
    // The next time that the finger is lifted saves all of them.
    if (_isTurning || edit == null || _levels.isEmpty) return;
    _levels.clear();
    try {
      await _edits.save(edit);
      if (!isClosed && state.trouble == EditedTrouble.unkept) {
        emit(state._with(trouble: () => null));
      }
    } on EditDocumentException {
      if (!isClosed) {
        emit(state._with(trouble: () => EditedTrouble.unkept));
      }
    }
  }

  @override
  Future<void> close() async {
    // A finger that is still down made a change too.
    final released = release();
    await stop();
    await released;
    await Future.wait([for (final heard in _hearing) heard.cancel()]);
    await super.close();
  }
}
