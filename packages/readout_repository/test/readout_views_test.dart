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
        'shown': ['time', 'levels'],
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
}
