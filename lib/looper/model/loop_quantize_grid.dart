import 'dart:math' as math;

import 'package:looper_repository/looper_repository.dart';

/// Quarter notes from one line of [note] to the next; null for Off.
double? _quarters(LoopQuantizeNote note) => switch (note) {
  LoopQuantizeNote.off => null,
  LoopQuantizeNote.quarter => 1,
  LoopQuantizeNote.eighth => 1 / 2,
  LoopQuantizeNote.eighthTriplet => 1 / 3,
  LoopQuantizeNote.sixteenth => 1 / 4,
  LoopQuantizeNote.sixteenthTriplet => 1 / 6,
};

/// Where Quantize's lines at [note] fall in a loop of [beats] beats, `0..1` of
/// the loop with both its ends: the lines the engine moves notes to. They
/// start again at every bar of [tsNum]/[tsDen], or at the loop's start when it
/// is not whole bars. Off has the quarter notes.
///
/// At most [most] of them: a longer loop shows every beat, then every bar.
List<double> loopQuantizeLines({
  required LoopQuantizeNote note,
  required int beats,
  required int tsNum,
  required int tsDen,
  int most = 64,
}) {
  if (beats <= 0 || tsNum <= 0 || tsDen <= 0) return const [];
  final bar = beats % tsNum == 0 ? tsNum : beats;
  List<double> lines(double step) => [
    for (var start = 0; start < beats; start += bar)
      for (var line = 0; line * step < bar - 1e-6; line++)
        (start + line * step) / beats,
    1,
  ];
  final step = (_quarters(note) ?? 1) * tsDen / 4;
  for (final wider in [step, math.max<double>(step, 1), bar.toDouble()]) {
    if (beats / wider <= most) return lines(wider);
  }
  return const [0, 1];
}
