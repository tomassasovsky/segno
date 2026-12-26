import 'package:companion/edit/checks/edit_checks.dart';
import 'package:companion/edit/edit.dart';
import 'package:companion/edit/grid/edit_wave.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import '../drawn_edit.dart';

void main() {
  group('checksOf', () {
    EditReady readyOf(TakeEdit edit, {Set<int> undrawn = const {}}) =>
        EditReady(
          name: '',
          history: EditHistory(edit),
          pictures: {
            for (var track = 0; track < edit.tracks.length; track++)
              if (!undrawn.contains(track))
                (track: track, dry: false): TrackPicture(
                  const EditPicture(framesPerPeak: 1 << 30, peaks: [200]),
                ),
          },
        );

    final checked = drawnEdit().readAs();

    test('has the beat until the player has looked at it', () {
      expect(checksOf(readyOf(drawnEdit())), contains(EditCheck.beat));
      expect(checksOf(readyOf(checked)), isNot(contains(EditCheck.beat)));
    });

    test('has the end while a track sounds up to it', () {
      expect(checksOf(readyOf(checked)), [EditCheck.end]);
    });

    test('has no end that fades, also when it is short', () {
      expect(checksOf(readyOf(fadeEnd(checked))), isEmpty);
      final short = checked.copyWith(
        columns: [
          ...checked.columns.take(12),
          EditColumn(
            part: 9,
            name: '',
            start: 12 * round,
            // A quarter of a second.
            length: rate ~/ 4,
            cells: checked.columns.last.cells,
          ),
        ],
      );
      expect(checksOf(readyOf(short)), [EditCheck.end]);
      expect(checksOf(readyOf(fadeEnd(short))), isEmpty);
    });

    test('has no end of tracks that are not heard', () {
      var edit = checked;
      for (var track = 0; track < edit.tracks.length; track++) {
        edit = edit.mixTrack(track, muted: true);
      }
      expect(checksOf(readyOf(edit)), isEmpty);
    });

    test('has no end as long as nobody knows how it sounds', () {
      expect(
        checksOf(readyOf(checked, undrawn: {for (var i = 0; i < 8; i++) i})),
        isEmpty,
      );
    });

    test('has nothing for a take without loops', () {
      expect(checksOf(readyOf(looseEdit())), isEmpty);
    });
  });

  group('fadeEnd', () {
    test('fades the last part, and only the last time round when all is one '
        'part', () {
      final edit = drawnEdit();
      expect(fadeEnd(edit).partFades(12, EditFade.fadeOut), isTrue);
      expect(fadeEnd(edit).columns.take(12), edit.columns.take(12));

      final one = edit.copyWith(
        columns: [for (final it in edit.columns) it.copyWith(part: 0)],
      );
      final faded = fadeEnd(one);
      expect(faded.columns.take(12), one.columns.take(12));
      expect(
        faded.columns.last.cells.map((cell) => (cell.fadeFrom, cell.fadeTo)),
        everyElement((1.0, 0.0)),
      );
    });
  });
}
