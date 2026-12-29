import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/grid.dart';

/// Where each track sounds, a row for each, as [gridEdit] takes them.
List<String> _rows(TakeEdit edit) => [
  for (var track = 0; track < edit.tracks.length; track++)
    [
      for (final column in edit.columns)
        if (column.cells[track].on) 'X' else '.',
    ].join(),
];

List<T> _of<T>(
  TakeEdit edit,
  T Function(EditCell cell) what, {
  int track = 0,
}) => [for (final column in edit.columns) what(column.cells[track])];

String _names(TakeEdit edit) =>
    edit.columns.map((column) => column.name).join();

void main() {
  const first = (column: 0, track: 0);

  group('SquareMoves', () {
    test('reach this square, those of the same name, or all that sound', () {
      final edit = gridEdit(['XXX.X'], parts: 'ABAAB');

      expect(edit.columnsIn(first, EditScope.here), [0]);
      expect(edit.columnsIn(first, EditScope.part), [0, 2]);
      expect(edit.columnsIn(first, EditScope.everywhere), [0, 1, 2, 4]);
    });

    test('reach only the same stretch when it has no name', () {
      final edit = gridEdit(['XXX'], parts: 'ABC').copyWith();
      final unnamed = edit.copyWith(
        columns: [
          edit.columns[0].copyWith(name: ''),
          edit.columns[1],
          edit.columns[2].copyWith(name: ''),
        ],
      );

      expect(unnamed.columnsIn(first, EditScope.part), [0]);
    });

    test('are only ever here in what was played live', () {
      final edit = gridEdit(['XX'], live: ['XX'], parts: 'AA');

      expect(edit.columnsIn((column: 0, track: 1), EditScope.everywhere), [0]);
    });

    test('setGain changes nothing beside its track', () {
      final edit = gridEdit(['XX', 'XX'])
          .setGain(first, EditScope.everywhere, 0.5);

      expect(_of(edit, (cell) => cell.gain), [0.5, 0.5]);
      expect(_of(edit, (cell) => cell.gain, track: 1), [1, 1]);
    });

    test('bringIn and takeOut reach the ones that do not sound too', () {
      final edit = gridEdit(['X..X'], parts: 'AAAB');

      expect(_rows(edit.bringIn(first, EditScope.part)), ['XXXX']);
      expect(_rows(edit.takeOut(first, EditScope.everywhere)), ['....']);
    });

    test('bringIn leaves out what is no time round, unless it is picked', () {
      final edit = gridEdit(['..']);
      final outside = edit.copyWith(
        columns: [
          edit.columns[0],
          EditColumn(
            part: 1,
            name: '',
            start: round,
            length: round,
            cells: edit.columns[1].cells,
          ),
        ],
      );

      expect(_rows(outside.bringIn(first, EditScope.everywhere)), ['X.']);
      expect(_rows(outside.bringIn((column: 1, track: 0), EditScope.here)), [
        '.X',
      ]);
    });

    test('takeOut silences what rings on too', () {
      final edit = gridEdit(['X.'])
          .withCell(1, cellAt(1, on: false, ringing: true));

      final silent = edit.takeOut((column: 1, track: 0), EditScope.here);

      expect(runsOf(edit, 0).single.length, 2 * round);
      expect(runsOf(silent, 0).single.length, round);
    });

    test('fade puts one in place of the other, and takes it back', () {
      final edit = gridEdit(['X']);

      final fadeIn = edit.fade(first, EditScope.here, EditFade.fadeIn);
      final fadeOut = fadeIn.fade(first, EditScope.here, EditFade.fadeOut);

      expect(_of(fadeIn, (cell) => (cell.fadeFrom, cell.fadeTo)), [(0, 1)]);
      expect(_of(fadeOut, (cell) => (cell.fadeFrom, cell.fadeTo)), [(1, 0)]);
      expect(fadeOut.fade(first, EditScope.here, EditFade.fadeOut), edit);
    });

    group('playBar', () {
      test('silences a bar, plays another one and puts it back', () {
        final edit = gridEdit(['XX']);

        TakeEdit play(TakeEdit edit, int source) =>
            edit.playBar(first, EditScope.everywhere, bar: 3, source: source);

        final silent = play(edit, EditCell.silentBar);
        final other = play(silent, 1);

        expect(_of(silent, (cell) => cell.barMap), [
          [0, 1, 2, -1],
          [0, 1, 2, -1],
        ]);
        expect(_of(other, (cell) => cell.barMap), [
          [0, 1, 2, 1],
          [0, 1, 2, 1],
        ]);
        expect(play(other, 3), edit);
      });

      test('starts again in a square with other bars', () {
        final edit = gridEdit(['XX'])
            .withCell(0, cellAt(0, barMap: [1, 0]))
            .playBar(
              (column: 1, track: 0),
              EditScope.everywhere,
              bar: 0,
              source: 2,
            );

        expect(_of(edit, (cell) => cell.barMap), [
          [2, 1, 2, 3],
          [2, 1, 2, 3],
        ]);
      });

      test('leaves out a time round that was stopped before the bar', () {
        final edit = gridEdit(['XX']);
        final stopped = edit.copyWith(
          columns: [
            edit.columns[0],
            EditColumn(
              part: 0,
              name: '-',
              start: round,
              length: bar * 5 ~/ 2,
              roundLength: round,
              cells: edit.columns[1].cells,
            ),
          ],
        );

        TakeEdit play({required int bar, required int source}) => stopped
            .playBar(first, EditScope.everywhere, bar: bar, source: source);

        expect(play(bar: 3, source: 0).columns[1], stopped.columns[1]);
        expect(play(bar: 0, source: 2).columns[1], stopped.columns[1]);
        expect(play(bar: 2, source: 0).columns[1].cells.single.barMap, [
          0,
          1,
          0,
          3,
        ]);
      });
    });

    test('takeFrom plays the same place of another part of that name', () {
      final edit = gridEdit(['XXXXXX'], live: ['X.XX.X'], parts: 'VCCVCC');
      const square = (column: 1, track: 1);

      expect(edit.sameElsewhere(square), isEmpty);
      expect(edit.sameElsewhere((column: 2, track: 1)), [5]);

      final taken = edit.takeFrom((column: 2, track: 1), 5);

      expect(taken.columns[2].cells[1].from, 5 * round);
      expect(taken.columns[2].cells[0].from, 2 * round);
    });
  });

  group('EditParts', () {
    test('number a name that comes again, and not a letter', () {
      final edit = gridEdit(['XXXXX'], parts: 'ABBAC');

      expect(
        [for (final part in edit.parts) (part.label, part.from, part.length)],
        [('A', 0, 1), ('B', 1, 2), ('A', 3, 1), ('C', 4, 1)],
      );
      expect(
        [for (final part in edit.namePart(3, 'Verse').parts) part.label],
        ['Verse 1', 'B', 'Verse 2', 'C'],
      );
    });

    test('say which loops come in and go out', () {
      final edit = gridEdit(['X.', '.X'], live: ['.X']);

      String names(List<EditTrack> tracks) =>
          tracks.map((track) => track.name).join(',');

      expect(names(edit.changeAt(0).added), 'Track 1');
      expect(names(edit.changeAt(1).added), 'Track 2');
      expect(names(edit.changeAt(1).removed), 'Track 1');
    });
  });

  group('PartMoves', () {
    final edit = gridEdit(['XXXXX'], parts: 'ABBCA');

    test('cutPart takes it out, and leaves the last one', () {
      expect(_names(edit.cutPart(2)), 'ACA');
      final last = gridEdit(['XX'], parts: 'AA');
      expect(last.cutPart(0), last);
    });

    test('playPartTwice makes a part of its own', () {
      final twice = edit.playPartTwice(1);

      expect(_names(twice), 'ABBBBCA');
      expect([for (final part in twice.parts) part.length], [1, 2, 2, 1, 1]);
      expect(twice.parts.map((part) => part.id).toSet(), hasLength(5));
    });

    test('lengthenPart repeats its last column', () {
      expect(_of(edit.lengthenPart(1), (cell) => cell.from ~/ round), [
        0,
        1,
        2,
        2,
        3,
        4,
      ]);
    });

    test('shortenPart takes its last column, but not the only one', () {
      expect(_of(edit.shortenPart(1), (cell) => cell.from ~/ round), [
        0,
        1,
        3,
        4,
      ]);
      expect(edit.shortenPart(0), edit);
    });

    test('movePart swaps it with its neighbour', () {
      expect(_names(edit.movePart(1, later: true)), 'ACBBA');
      expect(_names(edit.movePart(1, later: false)), 'BBACA');
      expect(edit.movePart(0, later: false), edit);
      expect(edit.movePart(4, later: true), edit);
    });

    test('movePart keeps two parts of one name apart', () {
      final moved = edit.movePart(3, later: true);

      expect(_names(moved), 'ABBAC');
      expect(moved.movePart(1, later: true).parts, hasLength(4));
    });

    test('namePart names every part that is called the same', () {
      expect(_names(edit.namePart(0, 'V')), 'VBBCV');
    });

    test('namePart names only one that had no name', () {
      final unnamed = edit.namePart(0, '');

      expect(_names(unnamed.namePart(4, 'E')), 'BBCE');
    });

    test('fadePart goes over all its columns, and is taken back', () {
      final faded = edit.fadePart(2, EditFade.fadeOut);

      expect(_of(faded, (cell) => (cell.fadeFrom, cell.fadeTo)), [
        (1, 1),
        (1, 0.5),
        (0.5, 0),
        (1, 1),
        (1, 1),
      ]);
      expect(faded.partFades(1, EditFade.fadeOut), isTrue);
      expect(faded.partFades(1, EditFade.fadeIn), isFalse);
      expect(faded.fadePart(1, EditFade.fadeOut), edit);
      expect(
        _of(
          faded.fadePart(1, EditFade.fadeIn),
          (cell) => (cell.fadeFrom, cell.fadeTo),
        ),
        [(1, 1), (0, 0.5), (0.5, 1), (1, 1), (1, 1)],
      );
    });

    test('a fade over the part goes with its length', () {
      List<(double, double)> fades(TakeEdit edit) =>
          _of(edit, (cell) => (cell.fadeFrom, cell.fadeTo));
      final faded = edit.fadePart(1, EditFade.fadeOut);

      final shorter = faded.shortenPart(1);
      expect(fades(shorter), [(1, 1), (1, 0), (1, 1), (1, 1)]);
      expect(fades(faded.shortenPart(2)), fades(shorter));

      final longer = shorter.lengthenPart(1);
      expect(fades(longer), fades(faded));
      expect(longer.partFades(1, EditFade.fadeOut), isTrue);
    });
  });

  group('TrackMoves', () {
    test('mixTrack changes what it is given', () {
      final track = gridEdit(['X'])
          .mixTrack(0, level: 0.5, pan: -1)
          .mixTrack(0, muted: true)
          .tracks[0];

      expect((track.level, track.pan, track.muted), (0.5, -1, true));
    });

    test('mixTrack moves a track 100 ms at most', () {
      final edit = gridEdit(['X']);

      expect(edit.mixTrack(0, late: 900).tracks[0].late, 200);
      expect(edit.mixTrack(0, late: -900).tracks[0].late, -200);
    });
  });

  group('BeatMoves', () {
    // Two bars of four beats in 4.615 seconds.
    TakeEdit jam() {
      final edit = gridEdit(['X']);
      return edit.copyWith(
        bars: 2,
        columns: [
          EditColumn(
            part: 0,
            name: 'A',
            start: 0,
            length: 9231,
            roundLength: 9231,
            cells: [cellAt(0)],
          ),
        ],
      );
    }

    test('bpm is what the drawing reads', () {
      expect(jam().readAs(bars: 1).bpm!.round(), 52);
      expect(jam().bpm!.round(), 104);
      expect(jam().readAs(bars: 1).beatChecked, isTrue);
    });

    test('there is no bpm without a loop', () {
      final edit = gridEdit(['X']);
      final free = edit.copyWith(
        columns: [
          EditColumn(
            part: 0,
            name: '',
            start: 0,
            length: round,
            cells: edit.columns[0].cells,
          ),
        ],
      );

      expect(free.bpm, isNull);
      expect(free.readAsTapped(const Duration(milliseconds: 500)), free);
    });

    test('a beat is an eighth in 6/8 and a quarter in 3/4', () {
      expect(jam().readAs(beats: 6).beatUnit, 8);
      expect(jam().readAs(beats: 3).beatUnit, 4);
    });

    test('readAs stays within the limits', () {
      final edit = jam().readAs(bars: 40, beats: 1);

      expect((edit.bars, edit.beats), (16, 2));
    });

    test('readAs never changes what sounds', () {
      final edit = gridEdit(['XX']).playBar(
        (column: 0, track: 0),
        EditScope.here,
        bar: 3,
        source: EditCell.silentBar,
      );

      final twice = edit.readAs(bars: 8);
      final odd = edit.readAs(bars: 3);

      expect(twice.columns[0].cells[0].barMap, [0, 1, 2, 3, 4, 5, -1, -1]);
      expect(runsOf(twice, 0), runsOf(edit, 0));
      expect(runsOf(odd, 0), runsOf(edit, 0));
      expect(odd.barsIn((column: 0, track: 0)), 4);
    });

    test('readAsTapped finds the beats and the bars', () {
      // Half as long as a beat of the first reading.
      final tapped = jam().readAsTapped(const Duration(milliseconds: 290));

      expect((tapped.bars, tapped.beats), (4, 4));

      // Three to the time round: no bars of four.
      final waltz = jam().readAsTapped(const Duration(milliseconds: 1540));

      expect((waltz.bars, waltz.beats), (1, 3));

      final prime = jam().readAsTapped(
        const Duration(microseconds: 9231 * 500 ~/ 11),
      );

      expect((prime.bars, prime.beats), (3, 4));
    });
  });

  group(EditHistory, () {
    test('takes steps back and does them again', () {
      final edit = gridEdit(['X']);
      final quiet = edit.mixTrack(0, level: 0.5);

      final history = EditHistory(edit).change(quiet);

      expect(history.canUndo, isTrue);
      expect(history.canRedo, isFalse);
      expect(history.undo().edit, edit);
      expect(history.undo().canRedo, isTrue);
      expect(history.undo().redo(), history);
    });

    test('has no step for no change, or past its ends', () {
      final history = EditHistory(gridEdit(['X']));

      expect(history.change(gridEdit(['X'])), same(history));
      expect(history.undo(), same(history));
      expect(history.redo(), same(history));
    });

    test('forgets what was taken back once there is another step', () {
      final edit = gridEdit(['X']);

      final history = EditHistory(edit)
          .change(edit.mixTrack(0, level: 0.5))
          .undo()
          .change(edit.mixTrack(0, level: 0.7));

      expect(history.canRedo, isFalse);
    });

    test('keeps 60 steps', () {
      final edit = gridEdit(['X']);
      var history = EditHistory(edit);
      for (var step = 1; step <= 70; step++) {
        history = history.change(edit.mixTrack(0, late: step));
      }

      var steps = 0;
      while (history.canUndo) {
        history = history.undo();
        steps++;
      }

      expect(steps, 60);
      expect(history.edit.tracks[0].late, 10);
    });
  });

  group(EditRun, () {
    test('cut keeps the levels of what is left', () {
      const run = EditRun(
        at: 100,
        from: 1000,
        length: 40,
        levels: [(at: 0, gain: 0), (at: 20, gain: 1), (at: 40, gain: 0)],
      );

      expect(
        run.cut(10, 30),
        const EditRun(
          at: 110,
          from: 1010,
          length: 20,
          levels: [(at: 0, gain: 0.5), (at: 10, gain: 1), (at: 20, gain: 0.5)],
        ),
      );
    });
  });
}
