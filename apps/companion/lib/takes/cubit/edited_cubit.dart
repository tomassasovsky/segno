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

  // Whether a finger is on a fader: its level is not saved yet.
  bool _isTurning = false;
  bool _isDrawing = false;

  // Counts the reads and the changes here: a read that something came after is
  // of an older edit.
  int _latest = 0;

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
    final latest = ++_latest;
    final folder = _folder;
    if (folder?.files != TakeFiles.everyTrack) return _show(null);
    final TakeEdit? edit;
    try {
      edit = await _edits.open(
        EditSource(takeId: _takeId, folder: folder!.path),
      );
    } on EditDocumentException {
      if (latest == _latest) _show(null, trouble: EditedTrouble.unread);
      return;
    }
    if (latest != _latest) return;
    _show(edit);
    await _draw();
  }

  void _show(TakeEdit? edit, {EditedTrouble? trouble}) {
    if (isClosed || _isTurning) return;
    if (edit == null) unawaited(stop());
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
    final undrawable = <int>{};
    while (!isClosed) {
      final EditedState(:edit, :dry) = state;
      if (edit == null) break;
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
        // It is drawn without them.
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
    _latest++;
    final turned = edit.mixTrack(track, level: level);
    emit(state._with(edit: turned));
    if (!state.isPlaying) return;
    _edits.change(turned).onError<EditSourceException>((_, _) {
      // It goes on as it was.
    }).ignore();
  }

  /// The finger is lifted.
  Future<void> release() async {
    final edit = state.edit;
    if (!_isTurning || edit == null) return;
    _isTurning = false;
    _latest++;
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
    unawaited(release());
    await stop();
    await Future.wait([for (final heard in _hearing) heard.cancel()]);
    await super.close();
  }
}
