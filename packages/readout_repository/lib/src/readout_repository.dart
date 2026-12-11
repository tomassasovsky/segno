import 'dart:async';
import 'dart:typed_data';

import 'package:readout_repository/src/models/performance_readout.dart';
import 'package:readout_repository/src/models/readout_command.dart';
import 'package:screen_link_client/screen_link_client.dart';

/// The Track display (the 7" readout) as the main screen's cubits use it:
/// what to draw there, and what a player did on it.
///
/// It wraps the main screen's end of the screen link the composition root
/// builds ([MainScreenLink]: the screen link on the appliance, the no-op
/// elsewhere), and encodes and decodes the maps that cross it: a
/// [PerformanceReadout] goes out as its map, a [ReadoutRefusal] as its name,
/// and a command map comes back as a [ReadoutCommand], a garbled one
/// dropped.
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

  /// Tells the readout the main screen refused a command it sent.
  void showRefusal(ReadoutRefusal refusal) => _link.showRefusal(refusal.name);

  /// Shows a touch calibration [target] on the Track display; see
  /// [MainScreenLink.showCalibrationTarget].
  Future<bool> showCalibrationTarget(
    ({double x, double y})? target, {
    String label = '',
  }) => _link.showCalibrationTarget(target, label: label);

  /// Each time the readout announces it is up, and so holds nothing.
  Stream<void> get windowReady => _link.windowReady;

  /// Each touch on the readout.
  Stream<void> get activity => _link.windowActivity;

  /// Each tap on the Track display while it shows a calibration target, in
  /// its normalized coordinates.
  Stream<({double x, double y})> get calibrationTaps => _link.calibrationTaps;

  /// Each change a player asks for on the readout's Loop panel.
  /// A garbled one is dropped.
  Stream<ReadoutCommand> get commands =>
      _link.readoutCommands.expand((map) => [?ReadoutCommand.fromMap(map)]);
}
