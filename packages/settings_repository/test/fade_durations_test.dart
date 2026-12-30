import 'package:flutter_test/flutter_test.dart';
import 'package:settings_repository/settings_repository.dart';

void main() {
  group(FadeDurations, () {
    test('detaches Custom membership and round-trips exact boundaries', () {
      final overrides = {0: 4000, 7: 30000};
      final value = FadeDurations(overrides: overrides);
      overrides.clear();
      expect(value.overrides, {0: 4000, 7: 30000});
      expect(FadeDurations.fromJson(value.toJson()), value);
      expect(value.hashCode, FadeDurations.fromJson(value.toJson()).hashCode);
      expect(
        FadeDurations(unit: FadeUnit.seconds, defaultMs: 500).valueOf(1),
        500,
      );
      expect(() => value.overrides[1] = 500, throwsUnsupportedError);
    });

    test(
      'rejects malformed values and noncanonical channels without coercion',
      () {
        for (final invalid in [0, 499, 501, 30001, 500.0, '500', double.nan]) {
          expect(
            () => FadeDurations.fromJson({
              'defaultMs': invalid,
              'overrides': const <String, dynamic>{},
            }),
            throwsFormatException,
          );
          expect(
            () => FadeDurations.fromJson({
              'defaultMs': 4000,
              'overrides': {'0': invalid},
            }),
            throwsFormatException,
          );
        }
        for (final key in ['-1', '8', '00', ' 0', 'x']) {
          expect(
            () => FadeDurations.fromJson({
              'defaultMs': 4000,
              'overrides': {key: 4000},
            }),
            throwsFormatException,
          );
        }
        for (final invalid in [
          null,
          <String, dynamic>{},
          {'defaultMs': 4000},
        ]) {
          expect(() => FadeDurations.fromJson(invalid), throwsFormatException);
        }
        expect(() => FadeDurations.defaults.valueOf(8), throwsFormatException);
      },
    );

    test('a record of seconds only keeps them, and opens in Loops', () {
      final value = FadeDurations.fromJson(const {
        'defaultMs': 8000,
        'overrides': {'3': 500},
      });
      expect(value.unit, FadeUnit.loops);
      expect((value.valueOf(null), value.customOf(3)), (1, null));
      final seconds = value.withUnit(FadeUnit.seconds);
      expect((seconds.valueOf(null), seconds.customOf(3)), (8000, 500));
    });

    test('each unit keeps its own times, and both round-trip', () {
      final value = FadeDurations(overrides: const {1: 9000})
          .withValue(null, 0.25)
          .withValue(1, 8)
          .withValue(2, 1)
          .withUnit(FadeUnit.seconds)
          .withValue(null, 500)
          .withValue(1, null);
      expect(value.overrides, isEmpty);
      expect(value.passOverrides, {1: 8.0, 2: 1.0});
      expect((value.defaultMs, value.defaultPasses), (500, 0.25));
      expect(FadeDurations.fromJson(value.toJson()), value);
      expect(value, isNot(value.withUnit(FadeUnit.loops)));
    });

    test('takes only the times of a unit', () {
      expect(
        [for (var i = 0; i < 6; i++) FadeUnit.loops.at(i)],
        [0.25, 0.5, 1, 2, 4, 8],
      );
      expect((FadeUnit.seconds.at(0), FadeUnit.seconds.at(59)), (500, 30000));
      for (final invalid in [0, 0.3, 3, 16, 500, double.nan]) {
        expect(
          () => FadeDurations.defaults.withValue(null, invalid),
          throwsFormatException,
        );
      }
      for (final record in [
        {'defaultPasses': 3},
        {'defaultPasses': '1'},
        {'unit': 'bars'},
        {
          'passOverrides': {'8': 1.0},
        },
        {
          'passOverrides': {'0': 0.3},
        },
      ]) {
        expect(
          () => FadeDurations.fromJson({
            'defaultMs': 4000,
            'overrides': const <String, dynamic>{},
            ...record,
          }),
          throwsFormatException,
        );
      }
    });
  });
}
