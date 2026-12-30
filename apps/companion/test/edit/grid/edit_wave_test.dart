import 'package:companion/edit/grid/edit_wave.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group(EditWave, () {
    /// Eight peaks of ten frames, the loudest of them 100.
    final picture = TrackPicture(
      const EditPicture(
        framesPerPeak: 10,
        peaks: [10, 20, 30, 40, 50, 60, 100, 0],
      ),
    );

    List<double> quarters(EditCell cell, {int late = 0}) {
      final wave = EditWave(
        picture: picture,
        cell: cell,
        length: 40,
        late: late,
        roundLength: 40,
      );
      return [
        for (var at = 0; at < 4; at++) wave.loudnessIn(at / 4, (at + 1) / 4),
      ];
    }

    test('is as large as its loudest place lets it be', () {
      expect(quarters(const EditCell(on: true, from: 40)), [.5, .6, 1, 0]);
    });

    test('has nothing where the square is silent', () {
      expect(quarters(const EditCell(on: false, from: 40)), [0, 0, 0, 0]);
    });

    test('has the volume and the fade of the square', () {
      expect(
        quarters(const EditCell(on: true, from: 40, gain: .5, fadeFrom: 0)),
        [0, .6 * .5 * .25, .25, 0],
      );
    });

    test('has the bars in the order they are played', () {
      expect(
        quarters(
          const EditCell(
            on: true,
            from: 40,
            barMap: [2, EditCell.silentBar, 2, 0],
          ),
        ),
        [1, 0, 1, .5],
      );
    });

    test('is later by what the track is', () {
      expect(quarters(const EditCell(on: true, from: 40), late: 10), [
        .4,
        .5,
        .6,
        1,
      ]);
    });

    test('has nothing before and after the recording', () {
      expect(quarters(const EditCell(on: true, from: 60)), [1, 0, 0, 0]);
      expect(quarters(const EditCell(on: true, from: 0), late: 20), [
        0,
        0,
        .1,
        .2,
      ]);
    });
  });

  group(TrackPicture, () {
    test('takes the noise of an input for silence', () {
      final picture = TrackPicture(
        const EditPicture(framesPerPeak: 10, peaks: [1, 0, 2]),
      );

      expect(picture.isSilentIn(0, 20), isTrue);
      expect(picture.isSilentIn(0, 30), isFalse);
    });
  });
}
