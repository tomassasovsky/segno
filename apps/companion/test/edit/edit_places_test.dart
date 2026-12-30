import 'package:companion/edit/edit_places.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'drawn_edit.dart';

void main() {
  group('EditPlaces', () {
    // Without its first half of the second column, as a stop leaves it.
    final drawn = drawnEdit();
    final edit = drawn.copyWith(
      columns: [
        drawn.columns.first,
        EditColumn(
          part: 1,
          name: 'Verse',
          start: round,
          length: round ~/ 2,
          roundLength: round,
          cells: drawn.columns[1].cells,
        ),
        drawn.columns[2],
      ],
    );

    test('has a frame for each place and a place for each frame', () {
      for (final (column, frame) in [
        (0.0, 0),
        (.5, round ~/ 2),
        (1.0, round),
        (1.5, round + round ~/ 4),
        (2.0, round + round ~/ 2),
        (3.0, edit.length),
      ]) {
        expect(edit.frameAt(column), frame, reason: '$column');
        expect(edit.columnAt(frame), column, reason: '$frame');
      }
    });

    test('ends at the end', () {
      expect(edit.frameAt(7), edit.length);
      expect(edit.columnAt(edit.length * 2), 3);
    });
  });
}
