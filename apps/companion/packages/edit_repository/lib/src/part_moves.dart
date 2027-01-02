import 'package:edit_repository/src/edit_part.dart';
import 'package:edit_repository/src/square_moves.dart';
import 'package:edit_repository/src/take_edit.dart';

/// What can be changed in the parts of an edit. Each gives a new edit, and
/// takes any column of the part.
extension PartMoves on TakeEdit {
  /// Takes the part out. The last one stays.
  TakeEdit cutPart(int column) {
    final part = partAt(column);
    if (part.length == columns.length) return this;
    return copyWith(columns: [...columns]..removeRange(part.from, part.to));
  }

  /// Puts a copy of the part after it, as a part of its own.
  TakeEdit playPartTwice(int column) {
    final part = partAt(column);
    final id = columns.fold(0, (id, it) => it.part > id ? it.part : id) + 1;
    return copyWith(
      columns: [...columns]
        ..insertAll(part.to, [
          for (final column in columns.sublist(part.from, part.to))
            column.copyWith(part: id),
        ]),
    );
  }

  /// Repeats the last column of the part. A fade over the part goes to its new
  /// end.
  TakeEdit lengthenPart(int column) {
    final part = partAt(column);
    return copyWith(
      columns: [...columns]..insert(part.to, columns[part.to - 1]),
    )._fadedAs(this, part);
  }

  /// Takes the last column of the part out. The last one stays. A fade over the
  /// part goes to its new end.
  TakeEdit shortenPart(int column) {
    final part = partAt(column);
    if (part.length == 1) return this;
    return copyWith(columns: [...columns]..removeAt(part.to - 1))
        ._fadedAs(this, part);
  }

  /// Fades the part that starts where [part] did in [before] over its new
  /// length, when it did as a whole.
  TakeEdit _fadedAs(TakeEdit before, EditPart part) {
    for (final fade in EditFade.values) {
      if (before.partFades(part.from, fade)) return fadePart(part.from, fade);
    }
    return this;
  }

  /// Swaps the part with the one before it, or with the one after it for
  /// [later]. The first and the last one have none.
  TakeEdit movePart(int column, {required bool later}) {
    final all = parts;
    final here = all.indexOf(partAt(column));
    final there = later ? here + 1 : here - 1;
    if (there < 0 || there == all.length) return this;
    final moved = [...all]
      ..removeAt(here)
      ..insert(there, all[here]);
    return copyWith(
      columns: [
        for (final part in moved) ...columns.sublist(part.from, part.to),
      ],
    );
  }

  /// Calls every part [name] that is called as this one. A stretch without a
  /// name gets one on its own.
  TakeEdit namePart(int column, String name) {
    final EditPart(:id, name: before) = partAt(column);
    return copyWith(
      columns: [
        for (final it in columns)
          if (before.isEmpty ? it.part == id : it.name == before)
            it.copyWith(name: name)
          else
            it,
      ],
    );
  }

  /// Whether all of the part fades this way as one.
  bool partFades(int column, EditFade fade) {
    final part = partAt(column);
    return _faded(part, fade).indexed.every(
      (faded) => Iterable<int>.generate(tracks.length).every((track) {
        final own = columns[part.from + faded.$1].cells[track];
        final cell = faded.$2.cells[track];
        return own.fadeFrom == cell.fadeFrom && own.fadeTo == cell.fadeTo;
      }),
    );
  }

  /// Fades all tracks over the whole part, in place of other fades, or not any
  /// more when it already fades that way.
  TakeEdit fadePart(int column, EditFade fade) {
    final part = partAt(column);
    return copyWith(
      columns: [...columns]
        ..replaceRange(
          part.from,
          part.to,
          _faded(part, partFades(column, fade) ? null : fade),
        ),
    );
  }

  /// The columns of [part] with [fade] over all of them, or with none.
  List<EditColumn> _faded(EditPart part, EditFade? fade) {
    final faded = <EditColumn>[];
    final there = columns.sublist(part.from, part.to);
    final length = there.fold(0, (sum, column) => sum + column.length);
    var at = 0;
    for (final column in there) {
      double gainAt(int frame) => switch (fade) {
        EditFade.fadeIn => frame / length,
        EditFade.fadeOut => 1 - frame / length,
        null => 1,
      };
      faded.add(
        column.copyWith(
          cells: [
            for (final cell in column.cells)
              cell.copyWith(
                fadeFrom: gainAt(at),
                fadeTo: gainAt(at + column.length),
              ),
          ],
        ),
      );
      at += column.length;
    }
    return faded;
  }
}
