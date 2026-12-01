import 'package:audio_values/audio_values.dart';
import 'package:test/test.dart';

void main() {
  group(GridDivision, () {
    test('codes are the persisted integers', () {
      expect(
        {for (final d in GridDivision.values) d.name: d.code},
        {
          'off': 0,
          'bar': 1,
          'half': 2,
          'quarter': 3,
          'eighth': 4,
          'sixteenth': 5,
        },
      );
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
    test('codes are the persisted integers', () {
      expect(
        {for (final t in RecordTiming.values) t.name: t.code},
        {
          'immediately': 0,
          'loopStart': 1,
          'bar': 2,
          'half': 3,
          'quarter': 4,
          'eighth': 5,
          'sixteenth': 6,
        },
      );
    });

    test('every code reads back as its timing', () {
      for (final timing in RecordTiming.values) {
        expect(RecordTiming.fromCode(timing.code), timing);
      }
    });

    test('an unknown or absent code reads as null', () {
      expect(RecordTiming.fromCode(null), isNull);
      expect(RecordTiming.fromCode(-1), isNull);
      expect(RecordTiming.fromCode(7), isNull);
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
