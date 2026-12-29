import 'dart:math' as math;

import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/meter_scale.dart';

/// The reading beside a meter: the peak in dBFS, or a word for
/// silence below the meter's floor.
///
/// Below the floor there is no reading to give, and a large negative number
/// would read as a level rather than as nothing coming out.
String routingDbfsLabel(AppLocalizations l10n, double peak) {
  if (peak <= 0) return l10n.routingOutputSilent;
  final db = 20 * (math.log(peak) / math.ln10);
  if (db < kMeterFloorDb) return l10n.routingOutputSilent;
  return l10n.routingOutputDbfs(db.toStringAsFixed(1));
}

/// The placement readout: "Center", or the side and how far.
String routingPlacementLabel(AppLocalizations l10n, double value) {
  final percent = (value.abs() * 100).round();
  if (percent == 0) return l10n.routingPanCenter;
  return value < 0
      ? l10n.routingPanLeftAmount(percent)
      : l10n.routingPanRightAmount(percent);
}
