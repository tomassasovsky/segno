import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/capture_count.dart';

/// [count] as the stage writes it (#1936): the figure and its small unit,
/// `2 / 4` bars, `3` bars, or `0:07` with no unit, which the estimate's
/// `≈ 2` bars replaces once there is one.
({String figure, String unit}) captureCountWords(
  AppLocalizations l10n,
  CaptureCount count,
) {
  if (count.ofBars > 0) {
    return (
      figure: '${count.bar} / ${count.ofBars}',
      unit: l10n.stageBarsUnit(count.ofBars),
    );
  }
  if (count.bar > 0) {
    return (figure: '${count.bar}', unit: l10n.stageBarsUnit(count.bar));
  }
  // Once the beat analysis estimates whole bars, they take the time's
  // place: the slot is sized for a count and its unit, not for both.
  if (count.approxBars > 0) {
    return (
      figure: '≈ ${count.approxBars}',
      unit: l10n.stageBarsUnit(count.approxBars),
    );
  }
  return (figure: elapsedFigure(count.seconds), unit: '');
}

/// [count] in one piece, as the readout writes it: `2 / 4 bars`, `0:07`.
String captureCountText(AppLocalizations l10n, CaptureCount count) {
  final words = captureCountWords(l10n, count);
  return words.unit.isEmpty ? words.figure : '${words.figure} ${words.unit}';
}
