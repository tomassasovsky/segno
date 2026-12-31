import 'package:flutter_test/flutter_test.dart';
import 'package:performance_repository/performance_repository.dart';

void main() {
  group(RemadeSound, () {
    RemadeSound sound({int frames = 10}) => RemadeSound(
      state: RemadeSoundState.making,
      frames: frames,
      total: 100,
      file: '/remade/0.wav.part',
    );

    test('is the same as one that is as far', () {
      expect(sound(), sound());
      expect(sound(), isNot(sound(frames: 20)));
    });
  });
}
