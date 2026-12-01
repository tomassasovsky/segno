import 'package:touch_calibration_client/touch_calibration_client.dart';

/// The affine matrix that best maps each of [observed] onto the [targets] at
/// the same index, by least squares; `null` when the points cannot fix one
/// (fewer than three, or all on one line).
///
/// [observed] are where the screen received the taps, already through the
/// matrix in force; [targets] are where the taps were aimed.
TouchMatrix? fitTouchMatrix(
  List<TouchPoint> observed,
  List<TouchPoint> targets,
) {
  if (observed.length != targets.length || observed.length < 3) return null;
  // Normal equations for each output row: (XᵀX)·p = Xᵀ·t, X rows [x, y, 1].
  var sxx = 0.0;
  var sxy = 0.0;
  var syy = 0.0;
  var sx = 0.0;
  var sy = 0.0;
  var tx = (x: 0.0, y: 0.0, one: 0.0);
  var ty = (x: 0.0, y: 0.0, one: 0.0);
  for (var i = 0; i < observed.length; i++) {
    final o = observed[i];
    final t = targets[i];
    sxx += o.x * o.x;
    sxy += o.x * o.y;
    syy += o.y * o.y;
    sx += o.x;
    sy += o.y;
    tx = (x: tx.x + o.x * t.x, y: tx.y + o.y * t.x, one: tx.one + t.x);
    ty = (x: ty.x + o.x * t.y, y: ty.y + o.y * t.y, one: ty.one + t.y);
  }
  final n = observed.length.toDouble();
  final m = [
    [sxx, sxy, sx],
    [sxy, syy, sy],
    [sx, sy, n],
  ];
  final row1 = _solve3(m, [tx.x, tx.y, tx.one]);
  final row2 = _solve3(m, [ty.x, ty.y, ty.one]);
  if (row1 == null || row2 == null) return null;
  return TouchMatrix(row1[0], row1[1], row1[2], row2[0], row2[1], row2[2]);
}

/// Solves the 3x3 system [m]·p = [v] by Cramer's rule; `null` when [m] is
/// singular, which here means the points do not span the screen.
List<double>? _solve3(List<List<double>> m, List<double> v) {
  double det(List<List<double>> a) =>
      a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) -
      a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0]) +
      a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0]);
  final d = det(m);
  if (d.abs() < 1e-12) return null;
  List<List<double>> replaced(int column) => [
    for (var r = 0; r < 3; r++) [...m[r]]..[column] = v[r],
  ];
  return [for (var c = 0; c < 3; c++) det(replaced(c)) / d];
}
