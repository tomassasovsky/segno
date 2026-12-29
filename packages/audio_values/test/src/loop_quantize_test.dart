import 'package:audio_values/audio_values.dart';
import 'package:test/test.dart';

void main() {
  group('LoopQuantize', () {
    test('every note and amount round-trips through its own code', () {
      final codes = <int>{};
      for (final note in LoopQuantizeNote.values) {
        for (final amount in [0, 5, 100]) {
          final setting = LoopQuantize(note, amount: amount);
          expect(LoopQuantize.fromCode(setting.code), setting);
          codes.add(setting.code);
        }
      }
      expect(codes, hasLength(LoopQuantizeNote.values.length * 3));
      expect(LoopQuantize.off.code, 100);
      expect(
        const LoopQuantize(LoopQuantizeNote.eighthTriplet, amount: 40).code,
        3040,
      );
    });

    test('a code no setting has reads as none', () {
      for (final code in [-1, 101, 999, 1101, 6000, 9100]) {
        expect(LoopQuantize.fromCode(code), isNull, reason: '$code');
      }
    });

    test('is equal by note and amount', () {
      const eighths = LoopQuantize(LoopQuantizeNote.eighth);
      final same = LoopQuantize.fromCode(2100)!;
      expect(identical(eighths, same), isFalse);
      expect(eighths, same);
      expect(eighths.hashCode, same.hashCode);
      expect(eighths, isNot(LoopQuantize.off));
      expect(
        eighths,
        isNot(const LoopQuantize(LoopQuantizeNote.eighth, amount: 99)),
      );
      expect('$eighths', 'LoopQuantize(eighth, 100%)');
    });
  });
}
