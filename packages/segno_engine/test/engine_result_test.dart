import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart';

void main() {
  group('EngineResult.fromCode', () {
    test('maps each known code', () {
      expect(EngineResult.fromCode(0), EngineResult.ok);
      expect(EngineResult.fromCode(-1), EngineResult.invalid);
      expect(EngineResult.fromCode(-2), EngineResult.alreadyRunning);
      expect(EngineResult.fromCode(-3), EngineResult.notRunning);
      expect(EngineResult.fromCode(-4), EngineResult.device);
      expect(EngineResult.fromCode(-5), EngineResult.unsupported);
      expect(EngineResult.fromCode(-6), EngineResult.capacity);
      expect(EngineResult.fromCode(-7), EngineResult.modeMismatch);
      expect(EngineResult.fromCode(-8), EngineResult.notReady);
      expect(EngineResult.fromCode(-9), EngineResult.reversed);
      expect(EngineResult.fromCode(-10), EngineResult.transformed);
      expect(EngineResult.fromCode(-12), EngineResult.tooLong);
      expect(EngineResult.fromCode(-16), EngineResult.noCommonCycle);
      expect(EngineResult.fromCode(-17), EngineResult.tracksChanged);
      expect(EngineResult.fromCode(-14), EngineResult.noInstrument);
      expect(EngineResult.fromCode(-15), EngineResult.unknownPatch);
      expect(EngineResult.fromCode(-20), EngineResult.externalClock);
      expect(EngineResult.fromCode(-21), EngineResult.syncLocked);
      expect(EngineResult.fromCode(-22), EngineResult.wouldClear);
    });

    test('maps unknown codes to invalid', () {
      expect(EngineResult.fromCode(42), EngineResult.invalid);
      expect(EngineResult.fromCode(-99), EngineResult.invalid);
    });
  });

  group('EngineResult.isOk', () {
    test('is true only for ok', () {
      expect(EngineResult.ok.isOk, isTrue);
      for (final result in EngineResult.values.where(
        (r) => r != EngineResult.ok,
      )) {
        expect(result.isOk, isFalse, reason: '${result.name} should not be ok');
      }
    });
  });

  group('EngineException', () {
    test('toString includes the result name', () {
      const exception = EngineException(EngineResult.device);
      expect(exception.toString(), contains('device'));
    });

    test('toString includes an optional message', () {
      const exception = EngineException(EngineResult.invalid, 'bad handle');
      expect(exception.toString(), contains('bad handle'));
    });
  });
}
