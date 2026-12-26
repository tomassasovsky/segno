import 'package:companion/edit/beat/beat_taps.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group(BeatTaps, () {
    const second = Duration.microsecondsPerSecond;

    Duration? tap(BeatTaps taps, List<int> at) {
      Duration? beat;
      for (final now in at) {
        beat = taps.tapAt(now);
      }
      return beat;
    }

    test('knows the beat from the fourth tap on, evened out', () {
      final taps = BeatTaps();
      expect(tap(taps, [0, second, 2 * second]), isNull);
      expect(
        taps.tapAt(3 * second + 300000),
        const Duration(microseconds: 1100000),
      );
    });

    test('begins again after a rest', () {
      final taps = BeatTaps();
      tap(taps, [0, second, 2 * second, 3 * second]);
      expect(tap(taps, [6 * second, 7 * second, 8 * second]), isNull);
      expect(tap(taps, [9 * second]), const Duration(seconds: 1));
    });

    test('forgets the taps before the last eight', () {
      expect(
        tap(BeatTaps(), [
          // Slow at first.
          for (var i = 0; i < 4; i++) i * second,
          for (var i = 1; i <= 8; i++) 3 * second + i * second ~/ 2,
        ]),
        const Duration(milliseconds: 500),
      );
    });
  });
}
