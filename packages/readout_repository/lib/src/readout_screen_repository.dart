import 'dart:async';

import 'package:readout_repository/src/models/performance_readout.dart';
import 'package:readout_repository/src/models/readout_command.dart';
import 'package:readout_repository/src/models/waveform_frame.dart';
import 'package:screen_link_client/screen_link_client.dart'
    show ReadoutScreenLink;

/// The readout screen's end of the screen link, as the readout's own screen
/// uses it: what the main screen wants drawn, and the way back for a touch.
///
/// It decodes what the [ReadoutScreenLink] the composition root builds
/// receives: frames merge onto the one before (a frame without peaks keeps
/// the shape on screen), readout maps become [PerformanceReadout]s, refusal
/// names [ReadoutRefusal]s, and a hide drops what the readout held, so the
/// next show starts blank and is re-seeded rather than flashing what the rig
/// showed before it was hidden. Each stream delivers synchronously, while
/// the link handles the message, and the repository keeps the latest of each
/// ([visible], [frame], [readout], [calibration]), so a listener that comes
/// later starts from what was last sent.
class ReadoutScreenRepository {
  /// Creates a [ReadoutScreenRepository] over [_link]; nothing is published
  /// until [start].
  new({required this._link}) {
    _subscriptions.addAll([
      _link.visibility.listen((visible) {
        _visible = visible;
        _visibility.add(visible);
        if (visible) return;
        _frame = emptyWaveformFrame;
        _frames.add(_frame);
        _readout = const PerformanceReadout();
        _readouts.add(_readout);
      }),
      _link.waveforms.listen((payload) {
        _frame = waveformFrameFrom(payload, _frame);
        _frames.add(_frame);
      }),
      _link.readouts.listen((map) {
        _readout = PerformanceReadout.fromMap(map);
        _readouts.add(_readout);
      }),
      _link.refusals.listen((name) {
        final refusal = ReadoutRefusal.fromName(name);
        if (refusal != null) _refusals.add(refusal);
      }),
      _link.calibrations.listen((step) {
        _calibration = step;
        _calibrations.add(step);
      }),
    ]);
  }

  final ReadoutScreenLink _link;
  final _subscriptions = <StreamSubscription<void>>[];
  bool _visible = false;
  WaveformFrame _frame = emptyWaveformFrame;
  PerformanceReadout _readout = const PerformanceReadout();
  ReadoutCalibration? _calibration;

  /// Whether the main screen last asked for the readout to be drawn; false
  /// until it says so.
  bool get visible => _visible;

  /// The latest waveform frame, merged onto the ones before.
  WaveformFrame get frame => _frame;

  /// The latest performance readout.
  PerformanceReadout get readout => _readout;

  /// The calibration step on screen, or `null` when none is.
  ReadoutCalibration? get calibration => _calibration;

  final _visibility = StreamController<bool>.broadcast(sync: true);
  final _frames = StreamController<WaveformFrame>.broadcast(sync: true);
  final _readouts = StreamController<PerformanceReadout>.broadcast(sync: true);
  final _refusals = StreamController<ReadoutRefusal>.broadcast(sync: true);
  final _calibrations = StreamController<ReadoutCalibration?>.broadcast(
    sync: true,
  );

  /// `true` each time the main screen wants the readout drawn, `false` each
  /// time it wants nothing drawn. Nothing is drawn until it says so, so a
  /// disabled readout preference never flashes the readout at boot.
  Stream<bool> get visibility => _visibility.stream;

  /// Each waveform frame, merged onto the one before.
  Stream<WaveformFrame> get frames => _frames.stream;

  /// Each performance readout.
  Stream<PerformanceReadout> get readouts => _readouts.stream;

  /// Each command the main screen refused, and why (a Clear tempo the tempo
  /// lock keeps).
  Stream<ReadoutRefusal> get refusals => _refusals.stream;

  /// Each calibration step to show, or `null` when calibration ends and the
  /// readout goes back to what it was showing.
  Stream<ReadoutCalibration?> get calibrations => _calibrations.stream;

  /// Publishes this end of the link and announces it to the main screen.
  void start() => _link.start();

  /// Records that this screen has rasterized its first frame, after which
  /// it answers the main screen's pings: an answer says the 7" draws, which
  /// the boot health gate needs to know (#976).
  void markRastered() => _link.markRastered();

  /// Tells the main screen a player touched the readout.
  void sendActivity() => _link.sendActivity();

  /// Sends [command] to the main screen, which applies it; the result comes
  /// back in the next readout, and a refusal on [refusals].
  void sendCommand(ReadoutCommand command) =>
      _link.sendCommand(command.toMap());

  /// Tells the main screen where a calibration tap landed, in the readout's
  /// normalized coordinates.
  void sendCalibrationTap(({double x, double y}) tap) =>
      _link.sendCalibrationTap(tap);

  /// Closes the link and the streams. The readout screen keeps this for
  /// its process's life; tests close it so its port does not keep the
  /// isolate alive.
  Future<void> dispose() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _link.dispose();
    await Future.wait([
      _visibility.close(),
      _frames.close(),
      _readouts.close(),
      _refusals.close(),
      _calibrations.close(),
    ]);
  }
}
