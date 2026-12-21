import 'package:readout_repository/readout_repository.dart';
import 'package:segno/tuner/cubit/tuner_cubit.dart';
import 'package:settings_repository/settings_repository.dart';

/// The views the readout swipes through, as the screen link carries them,
/// from the setup Setup › Displays › Readout views saved (SEG-237).
ReadoutViews readoutViewsOf(ReadoutViewSetup setup) => ReadoutViews(
  shown: [for (final view in setup.shown) _viewOf(view)],
  startsOn: _viewOf(setup.startsOn),
  follow: setup.follow,
);

ReadoutView _viewOf(ReadoutViewChoice choice) => switch (choice) {
  ReadoutViewChoice.selectedTrack => ReadoutView.selectedTrack,
  ReadoutViewChoice.tracks => ReadoutView.tracks,
  ReadoutViewChoice.time => ReadoutView.time,
  ReadoutViewChoice.song => ReadoutView.song,
  ReadoutViewChoice.pedals => ReadoutView.pedals,
  ReadoutViewChoice.levels => ReadoutView.levels,
};

/// The tuner's reading as the readout shows it, or null while it hears no
/// note.
ReadoutTuner? readoutTunerOf(TunerState state) {
  final pitch = state.pitch;
  if (pitch == null) return null;
  return ReadoutTuner(
    note: pitch.note,
    octave: pitch.octave,
    cents: pitch.cents.round(),
  );
}
