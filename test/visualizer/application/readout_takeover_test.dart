import 'package:flutter_test/flutter_test.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/visualizer/application/readout_takeover.dart';

void main() {
  group('readoutTakeoverOf', () {
    test('is none on a plain readout', () {
      expect(
        readoutTakeoverOf(const PerformanceReadout()),
        ReadoutTakeover.none,
      );
    });

    test('a count-in takes the readout over, even in Tuner mode', () {
      expect(
        readoutTakeoverOf(
          const PerformanceReadout(countInBeatsLeft: 3, mode: 'tuner'),
        ),
        ReadoutTakeover.countdown,
      );
    });

    test('a waiting section takes it over for its last bar only', () {
      const waiting = PerformanceReadout(
        song: true,
        songNow: 0,
        songNext: 1,
        songBeatsLeft: 4,
      );
      expect(readoutTakeoverOf(waiting), ReadoutTakeover.countdown);
      expect(
        readoutTakeoverOf(
          const PerformanceReadout(
            song: true,
            songNow: 0,
            songNext: 1,
            songBeatsLeft: 5,
          ),
        ),
        ReadoutTakeover.none,
      );
      expect(
        readoutTakeoverOf(
          const PerformanceReadout(songNext: 1, songBeatsLeft: 2),
        ),
        ReadoutTakeover.none,
      );
    });

    test('Tuner mode shows the tuner', () {
      expect(
        readoutTakeoverOf(const PerformanceReadout(mode: 'tuner')),
        ReadoutTakeover.tuner,
      );
    });
  });

  group('readoutViewsShownOf', () {
    const views = ReadoutViews(
      shown: [ReadoutView.song, ReadoutView.selectedTrack],
      startsOn: ReadoutView.song,
    );

    test('leaves Song out outside Song mode', () {
      expect(
        readoutViewsShownOf(const PerformanceReadout(views: views)),
        [ReadoutView.selectedTrack],
      );
      expect(
        readoutViewsShownOf(const PerformanceReadout(views: views, song: true)),
        [ReadoutView.song, ReadoutView.selectedTrack],
      );
    });

    test('the start falls back to the selected track when it is hidden', () {
      expect(
        readoutStartViewOf(const PerformanceReadout(views: views)),
        ReadoutView.selectedTrack,
      );
      expect(
        readoutStartViewOf(const PerformanceReadout(views: views, song: true)),
        ReadoutView.song,
      );
    });
  });
}
