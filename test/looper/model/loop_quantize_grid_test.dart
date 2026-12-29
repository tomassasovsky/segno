import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/model/loop_quantize_grid.dart';

void main() {
  List<double> lines(
    LoopQuantizeNote note, {
    int beats = 4,
    int tsNum = 4,
    int tsDen = 4,
  }) => loopQuantizeLines(note: note, beats: beats, tsNum: tsNum, tsDen: tsDen);

  Matcher near(List<double> places) => pairwiseCompare<double, double>(
    places,
    (a, b) => (a - b).abs() < 1e-9,
    'near',
  );

  test('each note value divides a bar, both ends included', () {
    expect(lines(LoopQuantizeNote.quarter), near([0, .25, .5, .75, 1]));
    expect(lines(LoopQuantizeNote.eighth), hasLength(9));
    expect(lines(LoopQuantizeNote.eighthTriplet), hasLength(13));
    expect(lines(LoopQuantizeNote.sixteenth), hasLength(17));
    expect(lines(LoopQuantizeNote.sixteenthTriplet), hasLength(25));
    expect(
      lines(LoopQuantizeNote.off),
      lines(LoopQuantizeNote.quarter),
      reason: 'Off keeps the quarter notes',
    );
  });

  test('the lines start again at every bar of 7/8', () {
    expect(
      lines(LoopQuantizeNote.quarter, beats: 14, tsNum: 7, tsDen: 8),
      near([
        for (final beat in [0, 2, 4, 6, 7, 9, 11, 13, 14]) beat / 14,
      ]),
    );
  });

  test('a loop that is not whole bars counts from its start', () {
    expect(
      lines(LoopQuantizeNote.quarter, beats: 6),
      near([for (var beat = 0; beat <= 6; beat++) beat / 6]),
    );
  });

  test('a long loop shows its beats, then its bars', () {
    expect(lines(LoopQuantizeNote.sixteenth, beats: 32), hasLength(33));
    expect(lines(LoopQuantizeNote.sixteenth, beats: 128), hasLength(33));
  });

  test('an unknown length has none', () {
    expect(lines(LoopQuantizeNote.quarter, beats: 0), isEmpty);
  });
}
