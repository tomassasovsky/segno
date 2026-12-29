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
          const PerformanceReadout(
            countInBeatsLeft: 3,
            mode: 'tuner',
            views: ReadoutViews(follow: true),
          ),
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

    test("the selected track's start or stop takes it over for its last bar "
        'only (SEG-201)', () {
      expect(
        readoutTakeoverOf(const PerformanceReadout(waitBeatsLeft: 4)),
        ReadoutTakeover.countdown,
      );
      expect(
        readoutTakeoverOf(const PerformanceReadout(waitBeatsLeft: 5)),
        ReadoutTakeover.none,
      );
    });

    test('Tuner mode shows the tuner while the readout follows the foot '
        'mode', () {
      expect(
        readoutTakeoverOf(
          const PerformanceReadout(
            mode: 'tuner',
            views: ReadoutViews(follow: true),
          ),
        ),
        ReadoutTakeover.tuner,
      );
      expect(
        readoutTakeoverOf(const PerformanceReadout(mode: 'tuner')),
        ReadoutTakeover.none,
      );
    });
  });

  group('readoutViewsShownOf', () {
    const views = ReadoutViews(
      shown: [ReadoutView.song, ReadoutView.selectedTrack],
      startsOn: ReadoutView.song,
    );

    test('leaves Song out outside Song mode', () {
      expect(readoutViewsShownOf(const PerformanceReadout(views: views)), [
        ReadoutView.selectedTrack,
      ]);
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

  group('foot modes', () {
    const fade = ReadoutPedals(
      title: 'FADE MODE',
      help: '',
      pedals: [
        ReadoutPedal(
          button: 'undo',
          name: 'Undo',
          job: 'Time −',
          differs: true,
        ),
      ],
    );
    const same = ReadoutPedals(
      title: 'TRACKS MODE',
      help: '',
      pedals: [ReadoutPedal(button: 'undo', name: 'Undo', job: 'Undo')],
    );
    const views = ReadoutViews(
      shown: [ReadoutView.selectedTrack, ReadoutView.time],
      startsOn: ReadoutView.time,
    );

    test('a change to a mode whose pedals differ takes the readout over', () {
      const readout = PerformanceReadout(mode: 'fade', pedals: fade);
      expect(
        readoutTakeoverOf(readout, footModeChanged: true),
        ReadoutTakeover.footMode,
      );
      expect(readoutTakeoverOf(readout), ReadoutTakeover.none);
      expect(readoutShowsFootMode(readout), isTrue);
    });

    test('Tracks, Tuner and a mode no different from Tracks show none', () {
      expect(
        readoutShowsFootMode(const PerformanceReadout(pedals: same)),
        isFalse,
      );
      expect(
        readoutShowsFootMode(
          const PerformanceReadout(mode: 'peel', pedals: same),
        ),
        isFalse,
      );
      // Mute is a plate state, not a foot mode, though its pedals differ.
      const mute = PerformanceReadout(mode: 'mute', pedals: fade);
      expect(readoutShowsFootMode(mute), isFalse);
      expect(
        readoutTakeoverOf(mute, footModeChanged: true),
        ReadoutTakeover.none,
      );
      expect(
        readoutTakeoverOf(
          const PerformanceReadout(
            mode: 'tuner',
            views: ReadoutViews(follow: true),
          ),
          footModeChanged: true,
        ),
        ReadoutTakeover.tuner,
      );
    });

    test('following the foot mode adds Pedals and starts on it', () {
      const following = ReadoutViews(
        shown: [ReadoutView.selectedTrack, ReadoutView.time],
        startsOn: ReadoutView.time,
        follow: true,
      );
      const readout = PerformanceReadout(
        mode: 'fade',
        pedals: fade,
        views: following,
      );
      expect(readoutViewsShownOf(readout), [
        ReadoutView.selectedTrack,
        ReadoutView.time,
        ReadoutView.pedals,
      ]);
      expect(readoutStartViewOf(readout), ReadoutView.pedals);
      // Back in Tracks it starts on the chosen view.
      expect(
        readoutStartViewOf(
          const PerformanceReadout(pedals: same, views: following),
        ),
        ReadoutView.time,
      );
      // Not following, a foot mode changes nothing.
      expect(
        readoutStartViewOf(
          const PerformanceReadout(mode: 'fade', pedals: fade, views: views),
        ),
        ReadoutView.time,
      );
    });
  });
}
