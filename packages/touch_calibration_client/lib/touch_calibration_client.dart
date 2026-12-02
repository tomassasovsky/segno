/// Data client for appliance touch calibration (`segno-touch-ctl`): the
/// libinput matrix per screen. The fit that measures one lives in
/// `touch_calibration_repository`.
library;

export 'src/run_helper.dart' show RunHelper;
export 'src/system_touch_calibration_client.dart'
    show SystemTouchCalibrationClient, createTouchCalibrationClient;
export 'src/touch_calibration_client.dart'
    show TouchCalibrationClient, TouchScreen, UnsupportedTouchCalibrationClient;
export 'src/touch_matrix.dart' show TouchMatrix, TouchPoint;
