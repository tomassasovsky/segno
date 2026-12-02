import 'package:test/test.dart';
import 'package:touch_calibration_client/touch_calibration_client.dart';

void main() {
  group(TouchMatrix, () {
    test('parses the helper form and writes it back', () {
      final m = TouchMatrix.tryParse(' 1.1 0  -0.05\t0 0.9 0.02 ');
      expect(m, const TouchMatrix(1.1, 0, -0.05, 0, 0.9, 0.02));
      expect(
        m!.toArgument(),
        '1.100000 0.000000 -0.050000 0.000000 0.900000 0.020000',
      );
    });

    test('rejects anything but six finite numbers', () {
      expect(TouchMatrix.tryParse('1 0 0 0 1'), isNull);
      expect(TouchMatrix.tryParse('1 0 0 0 1 x'), isNull);
      expect(TouchMatrix.tryParse('1 0 0 0 1 NaN'), isNull);
    });

    test('maps a point', () {
      const m = TouchMatrix(2, 0, 0.1, 0, 0.5, -0.1);
      expect(m.map((x: 0.5, y: 0.4)), (x: 1.1, y: 0.1));
    });

    test('composes: after applies the inner matrix first', () {
      const scale = TouchMatrix(2, 0, 0, 0, 2, 0);
      const shift = TouchMatrix(1, 0, 0.1, 0, 1, 0.2);
      final both = shift.after(scale);
      final p = both.map((x: 0.3, y: 0.4));
      final q = shift.map(scale.map((x: 0.3, y: 0.4)));
      expect(p.x, closeTo(q.x, 1e-12));
      expect(p.y, closeTo(q.y, 1e-12));
    });

    test('prints the helper form', () {
      expect(
        const TouchMatrix(1.1, 0, -0.05, 0, 0.9, 0.02).toString(),
        'TouchMatrix(1.100000 0.000000 -0.050000 0.000000 0.900000 0.020000)',
      );
    });

    test('the identity changes nothing', () {
      const m = TouchMatrix(1.2, 0.1, -0.05, 0, 0.8, 0.1);
      expect(m.after(TouchMatrix.identity), m);
      expect(TouchMatrix.identity.after(m), m);
    });
  });
}
