import 'package:companion/edit/grid/trim.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import '../drawn_edit.dart';

void main() {
  group('Trim', () {
    final whole = looseEdit();

    test('moves an end, and each track begins with the column', () {
      final trimmed = whole.beginsAt(4000).endsAt(50000);

      expect(trimmed.kept, (from: 4000, to: 50000));
      expect(trimmed.columns.single.cells.map((cell) => cell.from), [
        4000,
        4000,
      ]);
    });

    test('gives back what was trimmed', () {
      expect(whole.beginsAt(4000).beginsAt(0), whole);
    });

    test('keeps at least a second', () {
      final trimmed = whole.endsAt(50000);

      expect(trimmed.beginsAt(60000).kept, (from: 48000, to: 50000));
      expect(trimmed.beginsAt(20000).endsAt(0).kept, (from: 20000, to: 22000));
    });

    test('stays in the take', () {
      expect(whole.beginsAt(-5).endsAt(whole.frames + 5), whole);
    });

    test('leaves a take of less than a second as it is', () {
      final short = whole.copyWith(
        columns: [
          const EditColumn(part: 0, name: '', start: 0, length: 900, cells: []),
        ],
      );

      expect(short.beginsAt(500).kept, (from: 0, to: 900));
    });
  });
}
