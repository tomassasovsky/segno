import 'package:flutter_test/flutter_test.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/tuner/cubit/tuner_cubit.dart';
import 'package:segno/tuner/pitch.dart';
import 'package:segno/visualizer/application/readout_view_facts.dart';
import 'package:settings_repository/settings_repository.dart';

void main() {
  group('readoutViewsOf', () {
    test('carries the views that are on, in order, and the start', () {
      final setup = ReadoutViewSetup.defaults
          .withView(ReadoutViewChoice.song, on: true)
          .withView(ReadoutViewChoice.tracks, on: true)
          .moved(3, 0)
          .startingOn(ReadoutViewChoice.tracks);
      expect(
        readoutViewsOf(setup),
        const ReadoutViews(
          shown: [
            ReadoutView.song,
            ReadoutView.selectedTrack,
            ReadoutView.tracks,
          ],
          startsOn: ReadoutView.tracks,
        ),
      );
    });
  });

  group('readoutTunerOf', () {
    test('is none while the tuner hears no note', () {
      expect(readoutTunerOf(const TunerState()), isNull);
    });

    test('rounds the cents of the note it hears', () {
      expect(
        readoutTunerOf(
          const TunerState(
            pitch: TunedPitch(note: 'E', octave: 2, cents: -4.6),
          ),
        ),
        const ReadoutTuner(note: 'E', octave: 2, cents: -5),
      );
    });
  });
}
