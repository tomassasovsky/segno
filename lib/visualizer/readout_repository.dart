import 'dart:async';
import 'dart:typed_data';

import 'package:segno/visualizer/performance_readout.dart';
import 'package:segno/visualizer/readout_command.dart';
import 'package:segno/visualizer/waveform_window_service.dart';

/// The Track display (the 7" readout) as the main screen's cubits use it:
/// what to draw there, and what a player did on it.
///
/// It wraps the [WaveformWindowService] the composition root builds: the
/// screen link on the appliance, the no-op elsewhere. That link stays in the
/// app, not in a data package, because it is the main screen's end of a
/// protocol between the app's two Flutter engines: it finds the readout
/// through `dart:ui`'s isolate name registry, and it carries the app's own
/// readout and command models, which the readout's end decodes.
///
/// Each of the link's single callbacks is a stream here. The link's callback
/// is set while the stream has a listener and cleared when the last one
/// cancels, and each stream delivers synchronously, so a listener hears the
/// link exactly when the callback would have.
class ReadoutRepository {
  /// Creates a [ReadoutRepository] over [_link].
  new({required this._link});

  final WaveformWindowService _link;

  late final StreamController<void> _ready = StreamController.broadcast(
    sync: true,
    onListen: () => _link.onWindowReady = () => _ready.add(null),
    onCancel: () => _link.onWindowReady = null,
  );

  late final StreamController<void> _activity = StreamController.broadcast(
    sync: true,
    onListen: () => _link.onWindowActivity = () => _activity.add(null),
    onCancel: () => _link.onWindowActivity = null,
  );

  late final StreamController<({double x, double y})> _calibrationTaps =
      StreamController.broadcast(
        sync: true,
        onListen: () => _link.onCalibrationTap = _calibrationTaps.add,
        onCancel: () => _link.onCalibrationTap = null,
      );

  late final StreamController<ReadoutCommand> _commands =
      StreamController.broadcast(
        sync: true,
        onListen: () => _link.onReadoutCommand = _commands.add,
        onCancel: () => _link.onReadoutCommand = null,
      );

  /// Whether the Track display is open.
  bool get isOpen => _link.isOpen;

  /// Opens the Track display; see [WaveformWindowService.open].
  Future<bool> open() => _link.open();

  /// Closes the Track display; see [WaveformWindowService.close].
  Future<void> close() => _link.close();

  /// Sends a waveform frame; see [WaveformWindowService.pushWaveform].
  Future<void> pushWaveform(
    Float32List samples,
    double progress,
    String selectedTrack,
  ) => _link.pushWaveform(samples, progress, selectedTrack);

  /// Sends the performance readout when it changed; see
  /// [WaveformWindowService.pushReadout].
  Future<void> pushReadout(PerformanceReadout readout) =>
      _link.pushReadout(readout);

  /// Tells the readout the main screen refused a command it sent.
  void showRefusal(ReadoutRefusal refusal) => _link.showRefusal(refusal);

  /// Shows a touch calibration [target] on the Track display; see
  /// [WaveformWindowService.showCalibrationTarget].
  Future<bool> showCalibrationTarget(
    ({double x, double y})? target, {
    String label = '',
  }) => _link.showCalibrationTarget(target, label: label);

  /// Each time the readout announces it is up, and so holds nothing.
  Stream<void> get windowReady => _ready.stream;

  /// Each touch on the readout.
  Stream<void> get activity => _activity.stream;

  /// Each tap on the Track display while it shows a calibration target, in
  /// its normalized coordinates.
  Stream<({double x, double y})> get calibrationTaps => _calibrationTaps.stream;

  /// Each change a player asks for on the readout's Loop panel.
  Stream<ReadoutCommand> get commands => _commands.stream;
}
