import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';

/// Whether this console can calibrate touch. False until [load] answers.
class TouchCalibrationSupportCubit extends Cubit<bool> {
  /// Creates a [TouchCalibrationSupportCubit] over the calibration
  /// repository.
  new({required this._calibration}) : super(false);

  final TouchCalibrationRepository _calibration;

  /// Asks the repository whether calibration is supported.
  void load() => unawaited(_load());

  Future<void> _load() async {
    final supported = await _calibration.isSupported();
    if (!isClosed) emit(supported);
  }
}
