import 'package:readout_repository/readout_repository.dart';
import 'package:segno/looper/model/interaction_mode.dart';

/// What takes the 7" readout over, whichever view is on (SEG-237).
enum ReadoutTakeover {
  /// Nothing: the view that is on shows.
  none,

  /// A count-in runs, or within the bar a waiting Song section starts, or the
  /// selected track starts or stops.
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
/// [footModeChanged]. A section change, or the selected track's start or
/// stop, takes the readout for its last bar only, so the digit counts beats,
/// not the whole section.
ReadoutTakeover readoutTakeoverOf(
  PerformanceReadout readout, {
  bool footModeChanged = false,
}) {
  final sectionDue =
      readout.song &&
      readout.songNext >= 0 &&
      readout.songBeatsLeft > 0 &&
      readout.songBeatsLeft <= readout.tsNum;
  final trackDue =
      readout.waitBeatsLeft > 0 && readout.waitBeatsLeft <= readout.tsNum;
  if (readout.countInBeatsLeft > 0 || sectionDue || trackDue) {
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

/// Whether [readout] is in a foot mode whose pedals it can show: any but
/// Tuner, which the tuner takes over. Record and Mute are the plate's own
/// states, not foot modes.
bool _inFootMode(PerformanceReadout readout) =>
    readout.mode != InteractionMode.record.token &&
    readout.mode != InteractionMode.mute.token &&
    readout.mode != InteractionMode.tuner.token;

/// Whether a change to [readout]'s mode shows its pedals.
bool readoutShowsFootMode(PerformanceReadout readout) =>
    _inFootMode(readout) &&
    (readout.pedals?.pedals.any((pedal) => pedal.differs) ?? false);

/// Whether [readout] follows its foot mode onto the Pedals view now.
bool _following(PerformanceReadout readout) =>
    readout.views.follow && _inFootMode(readout) && readout.pedals != null;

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
