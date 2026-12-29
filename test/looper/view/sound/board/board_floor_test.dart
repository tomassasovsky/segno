import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno/looper/view/sound/board/board_floor.dart';
import 'package:segno/theme/sound_board_palette.dart';

void main() {
  group('SoundFloor.colorAt', () {
    const palette = SoundBoardPalette.standard;
    const page = Size(1920, 1080);
    const middle = Offset(960, 1080 * 0.44);

    Color at(Offset place) => SoundFloor.colorAt(palette, page, place);

    test('is the light in the middle, its half shade out, then the ground', () {
      expect(at(middle), palette.floor.first);
      expect(
        at(middle + const Offset(1100 * 0.55, 0)),
        isSameColorAs(palette.floor[1]),
      );
      expect(
        at(middle + const Offset(0, 520 * 0.55)),
        isSameColorAs(palette.floor[1]),
      );
      expect(at(Offset(middle.dx, page.height)), palette.ground);
    });

    test('is between two of them on the way', () {
      expect(
        at(middle + const Offset(1100 * 0.275, 0)),
        isSameColorAs(Color.lerp(palette.floor[0], palette.floor[1], 0.5)!),
      );
    });
  });
}
