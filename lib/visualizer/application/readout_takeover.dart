import 'package:readout_repository/readout_repository.dart';

/// What takes the 7" readout over, whichever view is on (SEG-237).
enum ReadoutTakeover {
  /// Nothing: the view that is on shows.
  none,

  /// A count-in runs, or a waiting Song section starts within the bar.
  countdown,

  /// The foot mode is Tuner: the note it hears.
  tuner,
}

/// What takes [readout] over: a countdown first, then the tuner. A section
/// change takes the readout for its last bar only, so the digit counts
/// beats, not the whole section.
ReadoutTakeover readoutTakeoverOf(PerformanceReadout readout) {
  final sectionDue =
      readout.song &&
      readout.songNext >= 0 &&
      readout.songBeatsLeft > 0 &&
      readout.songBeatsLeft <= readout.tsNum;
  if (readout.countInBeatsLeft > 0 || sectionDue) {
    return ReadoutTakeover.countdown;
  }
  if (readout.mode == 'tuner') return ReadoutTakeover.tuner;
  return ReadoutTakeover.none;
}

/// The views a swipe goes through on [readout]: the ones turned on, less
/// Song outside Song mode, which has no sections to show.
List<ReadoutView> readoutViewsShownOf(PerformanceReadout readout) => [
  for (final view in readout.views.shown)
    if (view != ReadoutView.song || readout.song) view,
];

/// The view [readout] starts on: its chosen one while a swipe can reach it,
/// else the selected track.
ReadoutView readoutStartViewOf(PerformanceReadout readout) {
  final start = readout.views.startsOn;
  return readoutViewsShownOf(readout).contains(start)
      ? start
      : ReadoutView.selectedTrack;
}
