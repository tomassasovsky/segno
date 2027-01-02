import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

LoopAnchor _anchor({
  double position = 0.25,
  int lapMicros = 1000,
  bool running = true,
  bool reversed = false,
}) => LoopAnchor(
  at: 5000,
  position: position,
  lapMicros: lapMicros,
  running: running,
  reversed: reversed,
);

void main() {
  group(LoopAnchor, () {
    group('positionAt', () {
      test('moves on from its moment and starts over at the top', () {
        expect(_anchor().positionAt(5000), 0.25);
        expect(_anchor().positionAt(5500), closeTo(0.75, 1e-9));
        expect(_anchor().positionAt(5900), closeTo(0.15, 1e-9));
        expect(_anchor().positionAt(8000), closeTo(0.25, 1e-9));
      });

      test('says where the loop was before its moment', () {
        expect(_anchor().positionAt(4500), closeTo(0.75, 1e-9));
      });

      test('runs backwards', () {
        final anchor = _anchor(reversed: true);
        expect(anchor.positionAt(5100), closeTo(0.15, 1e-9));
        expect(anchor.positionAt(5500), closeTo(0.75, 1e-9));
      });

      test('stands still while the loop does', () {
        expect(_anchor(running: false).positionAt(9999), 0.25);
      });

      test('stands still in a loop with no length', () {
        expect(_anchor(lapMicros: 0).positionAt(9999), 0.25);
      });

      test('never reaches 1', () {
        final anchor = _anchor(position: 0, lapMicros: 1 << 62, reversed: true);
        expect(anchor.positionAt(5001), 0);
      });
    });
  });
}
