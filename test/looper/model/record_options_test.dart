import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/model/record_options.dart';

void main() {
  group('RecordOptions.firstLoopCanBeAuto', () {
    test('follows First loop length', () {
      expect(const RecordOptions().firstLoopCanBeAuto, isTrue);
      expect(
        const RecordOptions(defaultLengthBars: 4).firstLoopCanBeAuto,
        isFalse,
      );
    });

    test('is true for a track with its own Auto, but not in Multi', () {
      for (final (mode, auto) in const [
        (LooperMode.multi, false),
        (LooperMode.sync, true),
        (LooperMode.band, true),
      ]) {
        expect(
          RecordOptions(
            defaultLengthBars: 4,
            trackLengthPresetOverrides: const {1: 0, 2: 8},
            recordLengthMode: mode,
          ).firstLoopCanBeAuto,
          auto,
          reason: mode.name,
        );
      }
    });
  });
}
