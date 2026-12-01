import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';

/// Whether this console can calibrate touch. False until [load] answers,
/// and when it cannot answer.
class TouchCalibrationSupportCubit extends Cubit<bool> {
  /// Creates a [TouchCalibrationSupportCubit] over the calibration
  /// repository.
  new({required this._calibration, required this._log}) : super(false);

  final TouchCalibrationRepository _calibration;
  final LogSink _log;

  /// Asks the repository whether calibration is supported.
  void load() => unawaited(_load());

  Future<void> _load() async {
    final bool supported;
    try {
      supported = await _calibration.isSupported();
    } on Object catch (error, stack) {
      _log.error(
        'touch calibration support check failed',
        error: error,
        stack: stack,
      );
      return;
    }
    if (!isClosed) emit(supported);
  }
}
