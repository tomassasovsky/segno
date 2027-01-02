import 'package:edit_repository/src/take_edit.dart';
import 'package:edit_repository/src/track_moves.dart';
import 'package:edit_repository/src/track_pedals.dart';
import 'package:equatable/equatable.dart';

/// An edit and the steps that made it, to take back and to do again.
class EditHistory extends Equatable {
  /// Creates an [EditHistory] that begins with [edit].
  const new(this.edit) : _past = const [], _next = const [];

  const new _(this.edit, this._past, this._next);

  /// How many steps can be taken back.
  static const int maxSteps = 60;

  /// The edit now.
  final TakeEdit edit;

  final List<TakeEdit> _past;
  final List<TakeEdit> _next;

  /// Whether there is a step to take back.
  bool get canUndo => _past.isNotEmpty;

  /// Whether there is a step to do again.
  bool get canRedo => _next.isNotEmpty;

  /// Puts [edit] in the place of the one now, as one step. One that is the same
  /// is none.
  EditHistory change(TakeEdit edit) {
    if (edit == this.edit) return this;
    final past = [..._past, this.edit];
    return EditHistory._(
      edit,
      past.length > maxSteps ? past.sublist(1) : past,
      const [],
    );
  }

  /// Takes the last step back. It does nothing without one.
  EditHistory undo() => canUndo
      ? EditHistory._(_past.last, _past.sublist(0, _past.length - 1), [
          ..._next,
          edit,
        ])
      : this;

  /// Does the last step that was taken back again. It does nothing without
  /// one.
  EditHistory redo() => canRedo
      ? EditHistory._(_next.last, [
          ..._past,
          edit,
        ], _next.sublist(0, _next.length - 1))
      : this;

  /// Says what the track at [track] sounds like through [chains], in every step
  /// that has them there: the answer of the console is no step of the player.
  /// With null it is as it was played.
  EditHistory nameSound(int track, PedalChains chains, RemadeSound? sound) {
    TakeEdit named(TakeEdit edit) => edit.nameSound(track, chains, sound);
    return EditHistory._(
      named(edit),
      _past.map(named).toList(),
      _next.map(named).toList(),
    );
  }

  /// Puts [pedals] on the track at [track] in every step that has none there.
  /// They are those of the take, whose files leave out what they do: this is
  /// no step of the player either.
  EditHistory hearAs(int track, TrackPedals pedals) {
    TakeEdit heard(TakeEdit edit) => edit.tracks[track].pedals == null
        ? edit.copyWith(
            tracks: [
              for (final (index, it) in edit.tracks.indexed)
                if (index == track) it.withPedals(pedals) else it,
            ],
          )
        : edit;
    return EditHistory._(
      heard(edit),
      _past.map(heard).toList(),
      _next.map(heard).toList(),
    );
  }

  @override
  List<Object?> get props => [edit, _past, _next];
}
