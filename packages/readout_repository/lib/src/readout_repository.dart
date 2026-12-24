import 'dart:async';
import 'dart:typed_data';

import 'package:readout_repository/src/models/performance_readout.dart';
import 'package:readout_repository/src/models/waveform_frame.dart';
import 'package:screen_link_client/screen_link_client.dart';

/// The Track display (the 7" readout) as the main screen's cubits use it:
/// what to draw there, and what a player did on it.
///
/// It wraps the main screen's end of the screen link the composition root
/// builds ([MainScreenLink]: the screen link on the appliance, the no-op
/// elsewhere), and encodes and decodes the maps that cross it: a
/// [PerformanceReadout] goes out as its map.
///
/// The link's streams deliver synchronously, and so do the ones here, which
/// only decode them.
class ReadoutRepository {
  /// Creates a [ReadoutRepository] over [_link].
  new({required this._link});

  final MainScreenLink _link;

  /// Opens the Track display; see [MainScreenLink.open].
  Future<bool> open() => _link.open();

  /// Closes the Track display; see [MainScreenLink.close].
  Future<void> close() => _link.close();

  /// Sets the Track display's colours; see [MainScreenLink.setHighContrast].
  void setHighContrast({required bool on}) => _link.setHighContrast(on: on);

  /// Sends a waveform frame; see [MainScreenLink.pushWaveform].
  Future<void> pushWaveform(
    Float32List samples,
    double progress,
    String selectedTrack,
  ) => _link.pushWaveform(samples, progress, selectedTrack);

  /// Sends the performance readout when it changed; see
  /// [MainScreenLink.pushReadout].
  Future<void> pushReadout(PerformanceReadout readout) =>
      _link.pushReadout(readout.toMap());

  /// Asks the readout whether it draws: `true` once it has rasterized its
  /// first frame and answered (the boot health gate's readout check, #976).
  Future<bool> ping() => _link.ping();

  /// Shows a touch calibration [target] on the Track display; see
  /// [MainScreenLink.showCalibrationTarget].
  Future<bool> showCalibrationTarget(
    ({double x, double y})? target, {
    String label = '',
  }) => _link.showCalibrationTarget(target, label: label);

  /// Shows the step that finds the Track display's visible area, its line at
  /// [area]; see [MainScreenLink.showCalibrationArea].
  Future<bool> showCalibrationArea(ReadoutVisibleArea area) =>
      _link.showCalibrationArea(area);

  /// Each time a player moves a side of the visible area on the Track
  /// display: the area it makes.
  Stream<ReadoutVisibleArea> get calibrationAreas => _link.calibrationAreas;

  /// Each answer to the visible area's question there: `true` goes on to the
  /// touch targets, `false` cancels.
  Stream<bool> get calibrationAnswers => _link.calibrationAnswers;

  /// Each time the readout announces it is up, and so holds nothing.
  Stream<void> get windowReady => _link.windowReady;

  /// Each touch on the readout.
  Stream<void> get activity => _link.windowActivity;

  /// Each tap on the Track display while it shows a calibration target, in
  /// its normalized coordinates.
  Stream<({double x, double y})> get calibrationTaps => _link.calibrationTaps;
}
