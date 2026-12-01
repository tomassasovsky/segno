import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';

void main() {
  group('FadeImage.attenuated', () {
    test('is false at unity', () {
      expect(const FadeImage().attenuated, isFalse);
    });

    test('is true faded all the way out', () {
      expect(const FadeImage(amount: 0, target: 0).attenuated, isTrue);
    });

    test('is true below full level', () {
      expect(const FadeImage(amount: 0.5, target: 0.5).attenuated, isTrue);
      expect(const FadeImage(amount: 0.5).attenuated, isTrue);
    });

    test('is true at full level while fading toward a lower target', () {
      expect(
        const FadeImage(target: 0.2, fullTravelSeconds: 4).attenuated,
        isTrue,
      );
    });
  });
}
