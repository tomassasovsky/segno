import 'package:edit_repository/src/edit_bars.dart';
import 'package:edit_repository/src/edit_part.dart';
import 'package:edit_repository/src/take_edit.dart';

/// One track in one column.
typedef EditSquare = ({int column, int track});

/// How far a change of a square goes along its track.
enum EditScope {
  /// This square.
  here,

  /// Those in every part of the same name.
  part,

  /// All of them.
  everywhere,
}

/// Which way a fade goes.
enum EditFade {
  /// From silence.
  fadeIn,

  /// To silence.
  fadeOut,
}

/// What can be changed in the squares of an edit. Each gives a new edit.
///
/// What was played live is not the same each time, so a change of it is only
/// ever in one square.
extension SquareMoves on TakeEdit {
  /// The columns that a change of [square] reaches: of those that are not
  /// picked, only the ones that sound.
  List<int> columnsIn(EditSquare square, EditScope scope) => [
    for (final column in _scoped(square, scope))
      if (column == square.column || columns[column].cells[square.track].on)
        column,
  ];

  /// Makes it as loud as [gain], on top of the track's level.
  TakeEdit setGain(EditSquare square, EditScope scope, double gain) => _change(
    square,
    columnsIn(square, scope),
    (cell, _) => cell.copyWith(gain: gain),
  );

  /// Lets it sound.
  TakeEdit bringIn(EditSquare square, EditScope scope) => _change(
    square,
    // A loop has no time round outside of the others: there it comes only when
    // it is asked for.
    _scoped(square, scope).where(
      (column) =>
          column == square.column || columns[column].roundLength != null,
    ),
    (cell, _) => cell.copyWith(on: true),
  );

  /// Silences it, and what rang on there too.
  TakeEdit takeOut(EditSquare square, EditScope scope) => _change(
    square,
    _scoped(square, scope),
    (cell, _) => cell.copyWith(on: false, ringing: false),
  );

  /// Fades it over all of its length, in place of another fade, or not any more
  /// when it already fades that way.
  TakeEdit fade(EditSquare square, EditScope scope, EditFade fade) {
    final cell = columns[square.column].cells[square.track];
    final undone = switch (fade) {
      EditFade.fadeIn => cell.fadesIn,
      EditFade.fadeOut => cell.fadesOut,
    };
    return _change(
      square,
      columnsIn(square, scope),
      (cell, _) => cell.copyWith(
        fadeFrom: !undone && fade == EditFade.fadeIn ? 0 : 1,
        fadeTo: !undone && fade == EditFade.fadeOut ? 0 : 1,
      ),
    );
  }

  /// How many bars [square] is read as: those of the edit, or what they were
  /// when its bars were changed and no longer fit.
  int barsIn(EditSquare square) =>
      columns[square.column].cells[square.track].barMap?.length ?? bars;

  /// Plays [source] in place of [bar]: another bar of the square, the bar
  /// itself to put it back, or [EditCell.silentBar].
  ///
  /// It leaves out the times round that were stopped before one of the two.
  TakeEdit playBar(
    EditSquare square,
    EditScope scope, {
    required int bar,
    required int source,
  }) {
    final count = barsIn(square);
    return _change(square, columnsIn(square, scope), (cell, column) {
      final there = column.barsOf(count);
      if (column.roundLength == null ||
          bar >= there.length ||
          source >= there.length ||
          source != bar &&
              source >= 0 &&
              there[source].to - there[source].from <
                  there[bar].to - there[bar].from - _barSlack) {
        return cell;
      }
      final map = [
        for (final (index, own) in _barsOf(cell, count).indexed)
          if (index == bar) source else own,
      ];
      final isOwn = map.indexed.every((entry) => entry.$1 == entry.$2);
      return cell.withBars(isOwn ? null : map);
    });
  }

  /// The columns that [square] can sound like, for [takeFrom]: those at the
  /// same place in other parts of the same name, when the track sounds there
  /// for as long.
  List<int> sameElsewhere(EditSquare square) {
    final here = partAt(square.column);
    final place = square.column - here.from;
    return [
      for (final part in parts)
        if (part.id != here.id &&
            part.name == here.name &&
            part.name.isNotEmpty &&
            place < part.length)
          if (part.from + place case final column
              when columns[column].cells[square.track].on &&
                  columns[column].length >= columns[square.column].length)
            column,
    ];
  }

  /// Plays in [square] what the track plays in the column at [column].
  TakeEdit takeFrom(EditSquare square, int column) => _change(square, [
    square.column,
  ], (_, _) => columns[column].cells[square.track]);

  /// The columns of [scope] around [square].
  Iterable<int> _scoped(EditSquare square, EditScope scope) {
    if (tracks[square.track].isLive) return [square.column];
    final here = columns[square.column];
    return Iterable<int>.generate(columns.length).where(
      (column) => switch (scope) {
        EditScope.here => column == square.column,
        // Stretches without a name are not the same part.
        EditScope.part when here.name.isEmpty =>
          columns[column].part == here.part,
        EditScope.part => columns[column].name == here.name,
        EditScope.everywhere => true,
      },
    );
  }

  TakeEdit _change(
    EditSquare square,
    Iterable<int> where,
    EditCell Function(EditCell cell, EditColumn column) change,
  ) {
    final reached = where.toSet();
    return copyWith(
      columns: [
        for (final (index, column) in columns.indexed)
          if (reached.contains(index))
            column.copyWith(
              cells: [
                for (final (track, cell) in column.cells.indexed)
                  if (track == square.track) change(cell, column) else cell,
              ],
            )
          else
            column,
      ],
    );
  }
}

/// Bars of one time round can differ by a frame.
const int _barSlack = 1;

/// The bars of [cell] when it is read as [count]. One that is read otherwise
/// starts again with its own.
List<int> _barsOf(EditCell cell, int count) => switch (cell.barMap) {
  final map? when map.length == count => map,
  _ => [for (var bar = 0; bar < count; bar++) bar],
};
