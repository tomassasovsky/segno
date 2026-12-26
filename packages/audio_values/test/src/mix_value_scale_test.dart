import 'package:audio_values/audio_values.dart';
import 'package:test/test.dart';

void main() {
  group('mixerGainAt', () {
    test('is silence at the bottom and +6.02 dB at the top', () {
      expect(mixerGainAt(0), 0);
      expect(mixerGainAt(1), closeTo(2, 1e-12));
    });

    test('follows decibels in between', () {
      expect(mixerGainAt(0.5), closeTo(0.04472135955, 1e-10));
    });

    test('stops at its ends', () {
      expect(mixerGainAt(-0.1), 0);
      expect(mixerGainAt(1.1), mixerGainAt(1));
    });
  });

  group('mixerTravelFor', () {
    test('puts unity at 91% of the travel', () {
      expect(mixerTravelFor(1), closeTo(0.90880725226, 1e-10));
    });

    test('stops at its ends', () {
      expect(mixerTravelFor(0), 0);
      expect(mixerTravelFor(0.0001), 0);
      expect(mixerTravelFor(4), 1);
    });

    test('gives back the place of a gain', () {
      for (var step = 1; step <= 20; step++) {
        final travel = step / 20;
        expect(mixerTravelFor(mixerGainAt(travel)), closeTo(travel, 1e-12));
      }
    });
  });
}
