import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/touch_calibration/cubit/touch_calibration_cubit.dart';

/// What a calibration that failed at [failure] says.
String touchCalibrationFailureLabel(
  AppLocalizations l10n,
  TouchCalibrationFailure failure,
) => switch (failure) {
  .read => l10n.touchCalibrationReadFailed,
  .apply => l10n.touchCalibrationApplyFailed,
  .save => l10n.touchCalibrationSaveFailed,
  .undo => l10n.touchCalibrationUndoFailed,
};
