import 'package:audio_values/audio_values.dart';
import 'package:test/test.dart';

void main() {
  group(AuditionStart, () {
    test('defaults to a refusal that played nothing', () {
      const start = AuditionStart(result: EngineResult.invalid);
      expect(start.frames, 0);
      expect(start.rate, 0);
      expect(start.sourceRate, 0);
      expect(start.truncated, isFalse);
      expect(start.cancelled, isFalse);
    });

    test('compares by value, every field', () {
      const start = AuditionStart(
        result: EngineResult.ok,
        frames: 48000,
        rate: 48000,
        sourceRate: 44100,
        truncated: true,
        cancelled: true,
      );
      const same = AuditionStart(
        result: EngineResult.ok,
        frames: 48000,
        rate: 48000,
        sourceRate: 44100,
        truncated: true,
        cancelled: true,
      );
      expect(start, same);
      expect(start.hashCode, same.hashCode);
      // Each differs from start in one field alone.
      const variants = [
        AuditionStart(
          result: EngineResult.invalid,
          frames: 48000,
          rate: 48000,
          sourceRate: 44100,
          truncated: true,
          cancelled: true,
        ),
        AuditionStart(
          result: EngineResult.ok,
          frames: 1,
          rate: 48000,
          sourceRate: 44100,
          truncated: true,
          cancelled: true,
        ),
        AuditionStart(
          result: EngineResult.ok,
          frames: 48000,
          rate: 44100,
          sourceRate: 44100,
          truncated: true,
          cancelled: true,
        ),
        AuditionStart(
          result: EngineResult.ok,
          frames: 48000,
          rate: 48000,
          sourceRate: 48000,
          truncated: true,
          cancelled: true,
        ),
        AuditionStart(
          result: EngineResult.ok,
          frames: 48000,
          rate: 48000,
          sourceRate: 44100,
          cancelled: true,
        ),
        AuditionStart(
          result: EngineResult.ok,
          frames: 48000,
          rate: 48000,
          sourceRate: 44100,
          truncated: true,
        ),
      ];
      for (final variant in variants) {
        expect(start, isNot(variant));
      }
    });

    test('caps a preview at two minutes', () {
      expect(kAuditionMaxSeconds, 120);
    });
  });
}
