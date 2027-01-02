import 'package:edit_repository/edit_repository.dart';
import 'package:edit_repository/src/edit_sound.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/grid.dart';

/// Runs as the drawing's fixtures write them: the bars of the song it sounds in
/// and the bar of its loop it starts with.
List<(int, int, int)> _inBars(List<EditRun> runs) => [
  for (final run in runs) (run.at ~/ bar, run.end ~/ bar, run.from ~/ bar % 4),
];

void main() {
  group('runsOf', () {
    // The fixtures of the running demo, of its first take.
    group('gives what the drawing gives', () {
      const drums =
          '.'
          'XXXXXXXX'
          '.'
          'XX';

      test('for a loop that goes on', () {
        expect(_inBars(runsOf(gridEdit([drums]), 0)), [
          (4, 36, 0),
          (40, 48, 0),
        ]);
      });

      test('for bars that were silenced and borrowed', () {
        final edit = gridEdit([drums])
            .withCell(1, cellAt(1, barMap: [0, 1, 2, 1]))
            .withCell(2, cellAt(2, barMap: [0, 1, -1, 3]));

        expect(_inBars(runsOf(edit, 0)), [
          (4, 7, 0),
          (7, 8, 1),
          (8, 10, 0),
          (11, 36, 3),
          (40, 48, 0),
        ]);
      });

      test('for a voice that leaves out bars', () {
        final edit = gridEdit(['...XX..XXXXX'])
            .withCell(4, cellAt(4, barMap: [0, 1, 2, -1]))
            .withCell(7, cellAt(7, barMap: [-1, 1, 2, 3]))
            .withCell(9, cellAt(9, barMap: [0, 1, 2, -1]))
            .withCell(10, cellAt(10, barMap: [-1, 1, 2, 3]));

        expect(_inBars(runsOf(edit, 0)), [
          (12, 19, 0),
          (29, 39, 1),
          (41, 48, 1),
        ]);
      });
    });

    test('goes to another level in 5 ms', () {
      final edit = gridEdit(['XXX']).withCell(1, cellAt(1).copyWith(gain: 0.5));

      final run = runsOf(edit, 0).single;

      expect(run.levels, [
        (at: 0, gain: 1.0),
        (at: round, gain: 1.0),
        (at: round + join, gain: 0.5),
        (at: 2 * round, gain: 0.5),
        (at: 2 * round + join, gain: 1.0),
      ]);
    });

    test('draws a fade over the whole square, with a silent bar in it', () {
      final edit = gridEdit(['X'])
          .withCell(0, cellAt(0, barMap: [0, 1, -1, 3]).copyWith(fadeTo: 0));

      expect(
        [for (final run in runsOf(edit, 0)) run.levels],
        [
          [(at: 0, gain: 1.0), (at: bar, gain: 0.75), (at: 2 * bar, gain: 0.5)],
          [(at: 0, gain: 0.25), (at: bar, gain: 0.0)],
        ],
      );
    });

    test('cuts between a stem and its dry one', () {
      final edit = gridEdit(['X.X'])
          .withCell(1, const EditCell(on: true, from: round, dry: true));

      expect(
        [for (final run in runsOf(edit, 0)) (run.at, run.dry)],
        [(0, false), (round, true), (2 * round, false)],
      );
    });

    group('lets a loop ring on', () {
      test('where it was stopped, at the level it had', () {
        final edit = gridEdit(['XX.X'])
            .withCell(1, cellAt(1).copyWith(gain: 0.5))
            .withCell(2, cellAt(2, on: false, ringing: true));

        final run = runsOf(edit, 0).single;

        expect((run.at, run.length), (0, 4 * round));
        expect(run.gainAt(3 * round - 1), 0.5);
      });

      test('at the start, when the take begins with it', () {
        final edit = gridEdit(['.X'])
            .withCell(0, cellAt(0, on: false, ringing: true));

        expect(runsOf(edit, 0), [
          const EditRun(
            at: 0,
            from: 0,
            length: 2 * round,
            levels: [(at: 0, gain: 1)],
          ),
        ]);
      });

      test('but not after a column that was not before it', () {
        final edit = gridEdit(
          ['XX.X'],
          parts: 'ABCD',
        ).withCell(2, cellAt(2, on: false, ringing: true)).cutPart(1);

        expect(_inBars(runsOf(edit, 0)), [(0, 4, 0), (8, 12, 0)]);
      });
    });
  });

  group('soundsOf', () {
    List<EditRun> sounds(
      TakeEdit edit, {
      int track = 0,
      int from = 0,
      int? to,
      bool follows = false,
      int? rise,
    }) => soundsOf(
      edit,
      track,
      within: (from: from, to: to ?? edit.length),
      follows: follows,
      rise: rise,
    );

    test('leaves a track that nobody changed as it is', () {
      final sound = sounds(gridEdit(['XX'])).single;

      expect(sound.levels, [(at: 0, gain: 1.0)]);
      expect(sound.length, 2 * round);
    });

    test('lets the old run fade while the new one rises', () {
      final edit = gridEdit(['XXX'])
          .withCell(1, cellAt(0))
          .withCell(2, cellAt(0, on: false));

      final [old, next] = sounds(edit);

      expect(old.end, round + join);
      expect(old.levels, [
        (at: 0, gain: 1.0),
        (at: round, gain: 1.0),
        (at: round + join, gain: 0.0),
      ]);
      expect((next.at, next.from), (round, 0));
      // The recording begins there, so there is nothing to cut.
      expect(next.levels.first, (at: 0, gain: 1.0));
    });

    test('rises from a cut and falls to one in 5 ms', () {
      final sound = sounds(gridEdit(['.X.'])).single;

      expect((sound.at, sound.from), (round, round));
      expect(sound.levels, [
        (at: 0, gain: 0.0),
        (at: join, gain: 1.0),
        (at: round, gain: 1.0),
        (at: round + join, gain: 0.0),
      ]);
    });

    test('ends in the last frames of the song when it is cut there', () {
      final edit = gridEdit(['XX'], parts: 'AB').cutPart(1);

      final sound = sounds(edit).single;

      expect(sound.length, round);
      expect(sound.levels, [
        (at: 0, gain: 1.0),
        (at: round - join, gain: 1.0),
        (at: round, gain: 0.0),
      ]);
    });

    test('ends after the last frame when it comes round again', () {
      final sound = sounds(gridEdit(['XX']), to: round, follows: true).single;

      expect(sound.length, round + join);
    });

    test('rises as slowly as it is told where it goes on', () {
      final sound = sounds(gridEdit(['XX']), from: 100, rise: 40).single;

      expect((sound.at, sound.from), (100, 100));
      expect(sound.levels, [(at: 0, gain: 0.0), (at: 40, gain: 1.0)]);
    });

    test('has the level of the track, along its fades', () {
      final edit = gridEdit(['X'])
          .withCell(0, cellAt(0).copyWith(fadeTo: 0.5))
          .mixTrack(0, level: 2);

      expect(sounds(edit).single.levels, [
        (at: 0, gain: 2.0),
        (at: round, gain: 1.0),
      ]);
    });

    test('moves a track that is late, and what is before the start is cut', () {
      final edit = gridEdit(['XX']);

      final late = sounds(edit.mixTrack(0, late: 60)).single;
      final early = sounds(edit.mixTrack(0, late: -60)).single;

      expect((late.at, late.from, late.end), (60, 0, 2 * round));
      expect(late.levels.last, (at: 2 * round - 60, gain: 0.0));
      expect((early.at, early.from, early.end), (0, 60, 2 * round - 60));
      expect(early.levels.last, (at: join, gain: 1.0));
    });

    test('has nothing after the last frame of the recording', () {
      final edit = gridEdit(['XX'])
          .withCell(0, const EditCell(on: true, from: round + bar));

      expect(sounds(edit).first.length, 3 * bar);
    });

    test('is empty for a track that is not heard', () {
      final edit = gridEdit(['X', 'X']);

      expect(sounds(edit.mixTrack(0, muted: true)), isEmpty);
      expect(sounds(edit.mixTrack(1, alone: true)), isEmpty);
      expect(sounds(edit.mixTrack(0, level: 0)), isEmpty);
      expect(sounds(edit.mixTrack(0, alone: true)), isNotEmpty);
    });
  });
}
