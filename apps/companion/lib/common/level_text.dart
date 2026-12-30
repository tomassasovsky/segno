import 'dart:math' as math;

import 'package:companion/l10n/l10n.dart';

/// A linear [gain] as the console prints it, such as `−3.5 dB`, or the word for
/// silence.
String levelText(AppLocalizations l10n, double gain) {
  // Where the console prints −∞.
  if (gain <= 0.001) return l10n.levelOff;
  final db = 20 * math.log(gain) / math.ln10;
  if (db.abs() < 0.05) return '0.0 dB';
  return '${db > 0 ? '+' : '−'}${db.abs().toStringAsFixed(1)} dB';
}

/// A [pan] from -1 (left) to 1 (right) as a word, or a side and how far.
String panText(AppLocalizations l10n, double pan) {
  final amount = (pan.abs() * 100).round();
  if (amount == 0) return l10n.panCentre;
  return pan < 0 ? l10n.panLeft(amount) : l10n.panRight(amount);
}
