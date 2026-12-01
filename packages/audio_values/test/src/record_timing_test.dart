import 'package:audio_values/audio_values.dart';
import 'package:test/test.dart';

void main() {
  group(GridDivision, () {
    test('codes are the persisted integers', () {
      expect([for (final d in GridDivision.values) d.code], [0, 1, 2, 3, 4, 5]);
    });

    test('every code reads back as its division', () {
      for (final division in GridDivision.values) {
        expect(GridDivision.fromCode(division.code), division);
      }
    });

    test('an unknown code reads as off', () {
      expect(GridDivision.fromCode(6), GridDivision.off);
      expect(GridDivision.fromCode(-1), GridDivision.off);
    });
  });

  group(RecordTiming, () {
    test('codes are the declaration order', () {
      expect(
        [for (final t in RecordTiming.values) t.code],
        [0, 1, 2, 3, 4, 5, 6],
      );
      expect(RecordTiming.immediately.code, 0);
    });

    test('every code and name reads back as its timing', () {
      for (final timing in RecordTiming.values) {
        expect(RecordTiming.fromCode(timing.code), timing);
        expect(RecordTiming.fromName(timing.name), timing);
      }
    });

    test('an unknown or absent code or name reads as null', () {
      expect(RecordTiming.fromCode(null), isNull);
      expect(RecordTiming.fromCode(-1), isNull);
      expect(RecordTiming.fromCode(7), isNull);
      expect(RecordTiming.fromName(null), isNull);
      expect(RecordTiming.fromName('later'), isNull);
    });

    test('the gate off is immediately, whatever the division', () {
      for (final division in GridDivision.values) {
        expect(
          RecordTiming.of(quantize: false, division: division),
          RecordTiming.immediately,
        );
      }
    });

    test('the gate on names its division, and off is the loop start', () {
      expect(
        [
          for (final division in GridDivision.values)
            RecordTiming.of(quantize: true, division: division),
        ],
        [
          RecordTiming.loopStart,
          RecordTiming.bar,
          RecordTiming.half,
          RecordTiming.quarter,
          RecordTiming.eighth,
          RecordTiming.sixteenth,
        ],
      );
    });

    test('every timing but immediately splits back into its pair', () {
      for (final timing in RecordTiming.values) {
        expect(timing.quantize, timing != RecordTiming.immediately);
        if (timing == RecordTiming.immediately) {
          expect(timing.division, GridDivision.off);
          continue;
        }
        expect(
          RecordTiming.of(quantize: timing.quantize, division: timing.division),
          timing,
        );
      }
    });
  });
}
