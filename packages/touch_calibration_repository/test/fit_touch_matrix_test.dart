import 'package:test/test.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';

const _targets = <TouchPoint>[
  (x: 0.1, y: 0.1),
  (x: 0.9, y: 0.1),
  (x: 0.9, y: 0.9),
  (x: 0.1, y: 0.9),
  (x: 0.5, y: 0.5),
];

Matcher _closeTo(TouchMatrix expected) => predicate<TouchMatrix>(
  (m) => [
    (m.a, expected.a),
    (m.b, expected.b),
    (m.c, expected.c),
    (m.d, expected.d),
    (m.e, expected.e),
    (m.f, expected.f),
  ].every((p) => (p.$1 - p.$2).abs() < 1e-9),
  'close to $expected',
);

void main() {
  group(fitTouchMatrix, () {
    test('recovers the transform that moved the taps', () {
      // A panel whose taps land scaled and shifted from where they were
      // aimed: the fit is the inverse, mapping each landing back to its aim.
      const skew = TouchMatrix(0.9, 0.02, 0.04, -0.01, 1.08, -0.03);
      final observed = [for (final t in _targets) skew.map(t)];
      final fit = fitTouchMatrix(observed, _targets)!;
      for (var i = 0; i < _targets.length; i++) {
        final back = fit.map(observed[i]);
        expect(back.x, closeTo(_targets[i].x, 1e-9));
        expect(back.y, closeTo(_targets[i].y, 1e-9));
      }
    });

    test('of taps that already land where aimed is the identity', () {
      expect(
        fitTouchMatrix(_targets, _targets),
        _closeTo(TouchMatrix.identity),
      );
    });

    test('averages out an unsteady finger', () {
      final jitter = [0.004, -0.003, 0.002, -0.004, 0.001];
      final observed = [
        for (var i = 0; i < _targets.length; i++)
          (x: _targets[i].x + jitter[i], y: _targets[i].y - jitter[i]),
      ];
      final fit = fitTouchMatrix(observed, _targets)!;
      for (var i = 0; i < _targets.length; i++) {
        final back = fit.map(observed[i]);
        expect(back.x, closeTo(_targets[i].x, 0.01));
        expect(back.y, closeTo(_targets[i].y, 0.01));
      }
    });

    test('cannot fit fewer than three points, or points on one line', () {
      expect(
        fitTouchMatrix(_targets.sublist(0, 2), _targets.sublist(0, 2)),
        isNull,
      );
      const line = <TouchPoint>[
        (x: 0.1, y: 0.1),
        (x: 0.5, y: 0.5),
        (x: 0.9, y: 0.9),
      ];
      expect(fitTouchMatrix(line, line), isNull);
    });

    test('needs one target per tap', () {
      expect(fitTouchMatrix(_targets, _targets.sublist(0, 4)), isNull);
    });
  });
}
