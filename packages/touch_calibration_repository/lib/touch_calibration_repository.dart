/// One screen's touch calibration, and the fit that turns taps into a matrix.
library;

export 'package:touch_calibration_client/touch_calibration_client.dart'
    show
        TouchCalibrationClient,
        TouchMatrix,
        TouchPoint,
        TouchScreen,
        createTouchCalibrationClient;

export 'src/fit_touch_matrix.dart' show fitTouchMatrix;
export 'src/touch_calibration_repository.dart';
