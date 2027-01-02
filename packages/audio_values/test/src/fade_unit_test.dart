import 'package:audio_values/audio_values.dart';
import 'package:test/test.dart';

void main() {
  group(FadeUnit, () {
    test('has a step for each of its times, shortest first', () {
      for (final unit in FadeUnit.values) {
        final times = [
          for (var step = 0; step < unit.steps; step++) unit.at(step),
        ];
        expect(times, [...times]..sort());
        expect(times, contains(unit.initial));
        for (final (step, time) in times.indexed) {
          expect(unit.stepOf(time), step);
          expect(unit.has(time), isTrue);
        }
      }
    });

    test('refuses a time that it does not have', () {
      expect(() => FadeUnit.loops.stepOf(3), throwsFormatException);
      expect(() => FadeUnit.seconds.stepOf(700), throwsFormatException);
      expect(() => FadeUnit.seconds.stepOf(30500), throwsFormatException);
      expect(FadeUnit.loops.has(4000), isFalse);
      expect(FadeUnit.seconds.has(0), isFalse);
      expect(FadeUnit.seconds.has(double.nan), isFalse);
      expect(FadeUnit.loops.has(double.infinity), isFalse);
      expect(FadeUnit.seconds.has(double.infinity), isFalse);
    });

    test('the other one is the one to switch to', () {
      expect(FadeUnit.loops.other, FadeUnit.seconds);
      expect(FadeUnit.seconds.other, FadeUnit.loops);
    });
  });
}
