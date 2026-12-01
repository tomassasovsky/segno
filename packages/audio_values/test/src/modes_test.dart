import 'package:audio_values/audio_values.dart';
import 'package:test/test.dart';

void main() {
  group(ClickMode, () {
    test('codes are the persisted integers and read back', () {
      expect([for (final m in ClickMode.values) m.code], [0, 1, 2, 3]);
      for (final mode in ClickMode.values) {
        expect(ClickMode.fromCode(mode.code), mode);
      }
    });

    test('an unknown code reads as off', () {
      expect(ClickMode.fromCode(4), ClickMode.off);
    });
  });

  group(LooperMode, () {
    test('codes are the persisted integers and read back', () {
      expect([for (final m in LooperMode.values) m.code], [0, 1, 2, 3, 4]);
      for (final mode in LooperMode.values) {
        expect(LooperMode.fromCode(mode.code), mode);
      }
    });

    test('an unknown code reads as multi', () {
      expect(LooperMode.fromCode(5), LooperMode.multi);
    });
  });

  group(PitchMode, () {
    test('codes are the persisted integers and read back', () {
      expect(PitchMode.unchanged.code, 0);
      expect(PitchMode.followsSpeed.code, 1);
      for (final mode in PitchMode.values) {
        expect(PitchMode.fromCode(mode.code), mode);
      }
    });

    test('anything but 1 reads as unchanged', () {
      expect(PitchMode.fromCode(2), PitchMode.unchanged);
    });
  });

  test('EngineResult.isOk holds for ok alone', () {
    for (final result in EngineResult.values) {
      expect(result.isOk, result == EngineResult.ok);
    }
  });
}
