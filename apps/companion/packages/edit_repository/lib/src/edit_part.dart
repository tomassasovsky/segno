import 'package:edit_repository/src/take_edit.dart';
import 'package:equatable/equatable.dart';

/// Columns next to each other that are one part of the song.
class EditPart extends Equatable {
  /// Creates an [EditPart].
  const new({
    required this.id,
    required this.name,
    required this.label,
    required this.from,
    required this.length,
  });

  /// What [EditColumn.part] says in its columns.
  final int id;

  /// Its name, which other parts can have too. Empty where no loop was playing.
  final String name;

  /// Its name, and which one of that name it is when there are more. A letter
  /// has no number: it says which loops sound, and not which part it is.
  final String label;

  /// Its first column.
  final int from;

  /// How many columns it has.
  final int length;

  /// The first column after it.
  int get to => from + length;

  @override
  List<Object?> get props => [id, name, label, from, length];
}

/// The parts of an edit.
extension EditParts on TakeEdit {
  /// Its parts, in order.
  List<EditPart> get parts {
    final starts = [
      for (final (index, column) in columns.indexed)
        if (index == 0 || column.part != columns[index - 1].part) index,
    ];
    final count = <String, int>{};
    for (final start in starts) {
      count.update(
        columns[start].name,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    final before = <String, int>{};
    return [
      for (final (index, start) in starts.indexed)
        if (columns[start] case EditColumn(:final part, :final name))
          EditPart(
            id: part,
            name: name,
            label: switch (before[name] = (before[name] ?? 0) + 1) {
              final number when name.length > 1 && count[name]! > 1 =>
                '$name $number',
              _ => name,
            },
            from: start,
            length:
                (starts.elementAtOrNull(index + 1) ?? columns.length) - start,
          ),
    ];
  }

  /// The part that the column at [column] is in.
  EditPart partAt(int column) => parts.lastWhere((part) => part.from <= column);

  /// The loops that come in at the column at [column], and those that go out.
  /// What was played live is in neither.
  ({List<EditTrack> added, List<EditTrack> removed}) changeAt(int column) {
    bool sounds(int column, int track) =>
        column >= 0 && columns[column].cells[track].on;
    List<EditTrack> those(bool Function(int track) which) => [
      for (final (index, track) in tracks.indexed)
        if (!track.isLive && which(index)) track,
    ];
    return (
      added: those((t) => sounds(column, t) && !sounds(column - 1, t)),
      removed: those((t) => !sounds(column, t) && sounds(column - 1, t)),
    );
  }
}
