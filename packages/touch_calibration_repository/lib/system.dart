/// What the composition root constructs: the touch calibration client.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client factory.
library;

export 'package:touch_calibration_client/touch_calibration_client.dart'
    show createTouchCalibrationClient;
