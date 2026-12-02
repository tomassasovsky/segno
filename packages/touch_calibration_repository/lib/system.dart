/// What the composition root constructs: the touch calibration client.
/// The posix_spawn runner it takes comes from
/// `package:update_repository/system.dart`, the one library that
/// re-exports it.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client factory.
library;

export 'package:touch_calibration_client/touch_calibration_client.dart'
    show createTouchCalibrationClient;
