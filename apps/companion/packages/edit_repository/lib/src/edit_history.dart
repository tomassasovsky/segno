import 'package:edit_repository/src/take_edit.dart';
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

  @override
  List<Object?> get props => [edit, _past, _next];
}
