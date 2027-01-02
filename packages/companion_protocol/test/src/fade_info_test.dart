import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

void main() {
  group(FadeInfo, () {
    test('has the time of all tracks for one without its own', () {
      const fade = FadeInfo(unit: FadeUnit.loops, time: 2, own: {1: .25});

      expect(fade.of(0), 2);
      expect(fade.of(1), .25);
    });
  });
}
