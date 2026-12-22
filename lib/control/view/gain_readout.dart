import 'dart:math' as math;

/// A linear gain [v] as a signed dB readout, to one decimal (`+6.0 dB`,
/// `0.0 dB`, `−3.5 dB`, `−∞`).
String gainReadout(double v) {
  if (v <= 0.001) return '−∞';
  final db = 20 * (math.log(v) / math.ln10);
  if (db.abs() < 0.05) return '0.0 dB';
  return '${db >= 0 ? '+' : '−'}${db.abs().toStringAsFixed(1)} dB';
}
