import 'package:readout_repository/readout_repository.dart';

/// What takes the 7" readout over, whichever view is on (SEG-237).
enum ReadoutTakeover {
  /// Nothing: the view that is on shows.
  none,

  /// A count-in runs, or a waiting Song section starts within the bar.
  countdown,

  /// The foot mode is Tuner and the readout follows the foot mode: the
  /// note it hears.
  tuner,

  /// The foot mode just changed: for 2 s, the pedals that do something
  /// other than in Tracks mode.
  footMode,
}

/// How long a foot mode change takes the readout over.
const Duration kReadoutFootModeTakeover = Duration(seconds: 2);

/// What takes [readout] over: a countdown first, then the tuner while the
/// readout follows the foot mode (`Readout views`: "Follow the foot mode"
/// shows the tuner in Tuner mode), then a foot mode change while
/// [footModeChanged]. A section change takes the readout
/// for its last bar only, so the digit counts beats, not the whole section.
ReadoutTakeover readoutTakeoverOf(
  PerformanceReadout readout, {
  bool footModeChanged = false,
}) {
  final sectionDue =
      readout.song &&
      readout.songNext >= 0 &&
      readout.songBeatsLeft > 0 &&
      readout.songBeatsLeft <= readout.tsNum;
  if (readout.countInBeatsLeft > 0 || sectionDue) {
    return ReadoutTakeover.countdown;
  }
  if (readout.mode == 'tuner' && readout.views.follow) {
    return ReadoutTakeover.tuner;
  }
  if (footModeChanged && readoutShowsFootMode(readout)) {
    return ReadoutTakeover.footMode;
  }
  return ReadoutTakeover.none;
}

/// Whether a foot mode change to [readout]'s mode shows its pedals: any mode
/// but Tracks, which is where every pedal starts from, and Tuner, which the
/// tuner takes over.
bool readoutShowsFootMode(PerformanceReadout readout) =>
    readout.mode != 'record' &&
    readout.mode != 'tuner' &&
    (readout.pedals?.pedals.any((pedal) => pedal.differs) ?? false);

/// Whether [readout] follows its foot mode onto the Pedals view now.
bool _following(PerformanceReadout readout) =>
    readout.views.follow &&
    readout.mode != 'record' &&
    readout.mode != 'tuner' &&
    readout.pedals != null;

/// The views a swipe goes through on [readout]: the ones turned on, less
/// Song outside Song mode, which has no sections to show.
/// Following the foot mode adds Pedals, at the end, when it is not on.
List<ReadoutView> readoutViewsShownOf(PerformanceReadout readout) => [
  for (final view in readout.views.shown)
    if (view != ReadoutView.song || readout.song) view,
  if (_following(readout) && !readout.views.shown.contains(ReadoutView.pedals))
    ReadoutView.pedals,
];

/// The view [readout] starts on: Pedals while it follows a foot mode, its
/// chosen one while a swipe can reach it, else the selected track.
ReadoutView readoutStartViewOf(PerformanceReadout readout) {
  if (_following(readout)) return ReadoutView.pedals;
  final start = readout.views.startsOn;
  return readoutViewsShownOf(readout).contains(start)
      ? start
      : ReadoutView.selectedTrack;
}
