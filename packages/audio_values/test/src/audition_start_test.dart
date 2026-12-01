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

    test('compares by value', () {
      const start = AuditionStart(
        result: EngineResult.ok,
        frames: 48000,
        rate: 48000,
        sourceRate: 44100,
        truncated: true,
      );
      const same = AuditionStart(
        result: EngineResult.ok,
        frames: 48000,
        rate: 48000,
        sourceRate: 44100,
        truncated: true,
      );
      expect(start, same);
      expect(start.hashCode, same.hashCode);
      expect(start, isNot(const AuditionStart(result: EngineResult.ok)));
    });

    test('caps a preview at two minutes', () {
      expect(kAuditionMaxSeconds, 120);
    });
  });
}
