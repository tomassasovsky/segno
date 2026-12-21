import 'package:readout_repository/readout_repository.dart';
import 'package:test/test.dart';

void main() {
  group(ReadoutViews, () {
    test('survives a round trip through the channel payload', () {
      const views = ReadoutViews(
        shown: [ReadoutView.selectedTrack, ReadoutView.song, ReadoutView.time],
        startsOn: ReadoutView.song,
      );
      expect(ReadoutViews.fromMap(views.toMap()), views);
    });

    test('a garbled payload reads as the selected track alone', () {
      expect(ReadoutViews.fromMap('time'), const ReadoutViews());
      expect(
        ReadoutViews.fromMap(const {'shown': 'time'}),
        const ReadoutViews(),
      );
    });

    test('always shows the selected track and drops unknown views', () {
      final views = ReadoutViews.fromMap(const {
        'shown': ['time', 'meters'],
        'startsOn': 'time',
      });
      expect(views.shown, [ReadoutView.selectedTrack, ReadoutView.time]);
      expect(views.startsOn, ReadoutView.time);
    });

    test('a start that is not shown reads as the first view', () {
      final views = ReadoutViews.fromMap(const {
        'shown': ['selectedTrack', 'tracks'],
        'startsOn': 'song',
      });
      expect(views.startsOn, ReadoutView.selectedTrack);
    });
  });

  group(ReadoutTuner, () {
    test('survives a round trip through the channel payload', () {
      const tuner = ReadoutTuner(note: 'C#', octave: 3, cents: 12);
      expect(ReadoutTuner.fromMap(tuner.toMap()), tuner);
    });

    test('a garbled reading is none', () {
      expect(ReadoutTuner.fromMap(null), isNull);
      expect(
        ReadoutTuner.fromMap(const {'note': 'A', 'octave': 4, 'cents': 1.5}),
        isNull,
      );
    });
  });

  group(ReadoutPedals, () {
    test('round-trips, and drops a pedal it cannot read', () {
      const pedals = ReadoutPedals(
        title: 'FADE MODE',
        help: 'Press a track pedal.',
        tone: ReadoutModeTone.tool,
        pedals: [
          ReadoutPedal(
            button: 'mode',
            name: 'Mode',
            job: 'Exit',
            differs: true,
            exit: true,
          ),
          ReadoutPedal(button: 'undo', name: 'Undo', job: ''),
        ],
      );
      expect(ReadoutPedals.fromMap(pedals.toMap()), pedals);
      expect(
        ReadoutPedals.fromMap({
          'title': 'T',
          'help': 'H',
          'pedals': [
            {'button': 1},
          ],
        }),
        const ReadoutPedals(title: 'T', help: 'H'),
      );
      expect(ReadoutPedals.fromMap(null), isNull);
      expect(ReadoutPedals.fromMap({'title': 'T'}), isNull);
    });
  });

  group(ReadoutLevels, () {
    test('drops a clip it cannot read', () {
      for (final clipped in [
        'in:x',
        'out:',
        'in:99999999999999999999',
        'side:1',
        3,
      ]) {
        expect(
          ReadoutLevels.fromMap({'clipped': clipped})?.clipped,
          isNull,
          reason: '$clipped',
        );
      }
      expect(ReadoutLevels.fromMap({'clipped': 'out:1'})?.clipped, 'out:1');
    });

    test('round-trips', () {
      const levels = ReadoutLevels(
        inputs: [
          ReadoutMeter(name: 'Vocal mic', fill: 96, peak: 99, clip: true),
        ],
        outputs: [ReadoutMeter(name: '', fill: 70, peak: 78)],
        outputChannels: 2,
        clipped: 'in:0',
        clippedAgo: 2,
      );
      expect(ReadoutLevels.fromMap(levels.toMap()), levels);
      expect(ReadoutLevels.fromMap(null), isNull);
      expect(ReadoutMeter.fromMap({'name': 'x'}), isNull);
    });
  });

  test('a readout carries its pedals, levels and following', () {
    const readout = PerformanceReadout(
      views: ReadoutViews(follow: true),
      pedals: ReadoutPedals(title: 'T', help: 'H'),
      levels: ReadoutLevels(clippedAgo: 1),
    );
    expect(PerformanceReadout.fromMap(readout.toMap()), readout);
  });
}
