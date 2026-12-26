import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';

/// Whether this device can calibrate touch.
enum TouchCalibrationSupport {
  /// Not answered yet.
  checking,

  /// It can.
  supported,

  /// It cannot.
  unsupported,

  /// The question itself failed, so it is not known.
  failed,
}

/// Asks once whether this device can calibrate touch.
class TouchCalibrationSupportCubit extends Cubit<TouchCalibrationSupport> {
  /// Creates a [TouchCalibrationSupportCubit] over the calibration
  /// repository.
  new({required this._calibration, required this._log})
    : super(TouchCalibrationSupport.checking);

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
      if (!isClosed) emit(TouchCalibrationSupport.failed);
      return;
    }
    if (isClosed) return;
    emit(
      supported
          ? TouchCalibrationSupport.supported
          : TouchCalibrationSupport.unsupported,
    );
  }
}
