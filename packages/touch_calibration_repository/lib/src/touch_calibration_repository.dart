import 'package:touch_calibration_client/touch_calibration_client.dart';
import 'package:touch_calibration_repository/src/fit_touch_matrix.dart';

/// One screen's touch calibration. Thin facade over [TouchCalibrationClient]
/// so a cubit depends on this package and not on the data client.
class TouchCalibrationRepository {
  /// Creates a [TouchCalibrationRepository] over [_client].
  const new({required this._client});

  final TouchCalibrationClient _client;

  /// Whether this device can calibrate touch at all.
  Future<bool> isSupported() => _client.isSupported();

  /// The calibration in force on [screen]; `null` when none is set.
  Future<TouchMatrix?> read(TouchScreen screen) => _client.read(screen);

  /// Applies [matrix] to [screen] now without storing it.
  Future<void> apply(TouchScreen screen, TouchMatrix matrix) =>
      _client.apply(screen, matrix);

  /// Stores [matrix] for [screen] and applies it now.
  Future<void> write(TouchScreen screen, TouchMatrix matrix) =>
      _client.write(screen, matrix);

  /// Applies [screen]'s stored calibration again.
  Future<void> restore(TouchScreen screen) => _client.restore(screen);

  /// The matrix that best maps [observed] onto [targets], or `null` when
  /// the points cannot fix one.
  TouchMatrix? fit(List<TouchPoint> observed, List<TouchPoint> targets) =>
      fitTouchMatrix(observed, targets);
}
