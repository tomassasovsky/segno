import 'package:audio_values/audio_values.dart';
import 'package:test/test.dart';

void main() {
  group(EffectSnapshot, () {
    test('hands back the wire map it was given', () {
      final snapshot = EffectSnapshot(const {'type': 3, 'enabled': false});
      expect(snapshot.toJson(), {'type': 3, 'enabled': false});
    });

    test('keeps its own copy, which cannot be changed', () {
      final source = <String, dynamic>{'type': 3};
      final snapshot = EffectSnapshot(source);
      source['type'] = 4;
      expect(snapshot.toJson(), {'type': 3});
      expect(() => snapshot.toJson()['type'] = 5, throwsUnsupportedError);
    });
  });
}
