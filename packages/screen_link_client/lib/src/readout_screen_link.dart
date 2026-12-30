import 'dart:async';
import 'dart:isolate';

import 'package:screen_link_client/src/screen_link.dart';

/// The readout's end of the screen link: what the main screen pushes, as
/// the wire's plain maps, and the way back for a touch on the readout.
///
/// Each stream delivers synchronously, while the message is being handled,
/// so whatever a listener does with a frame or a readout is done before the
/// main screen is told it landed.
class ReadoutScreenLink {
  /// Creates a [ReadoutScreenLink]; nothing is published until [start].
  new({required this._directory});

  final PortDirectory _directory;
  ReceivePort? _inbox;
  SendPort? _main;
  var _rastered = false;

  final _visibility = StreamController<bool>.broadcast(sync: true);
  final _highContrasts = StreamController<bool>.broadcast(sync: true);
  final _waveforms = StreamController<Map<Object?, Object?>>.broadcast(
    sync: true,
  );
  final _readouts = StreamController<Map<Object?, Object?>>.broadcast(
    sync: true,
  );
  final _calibrations =
      StreamController<
        ({({double x, double y}) target, String label})?
      >.broadcast(sync: true);

  final _calibrationAreas =
      StreamController<({int left, int top, int right, int bottom})>.broadcast(
        sync: true,
      );

  /// `true` each time the main screen wants the readout drawn, `false` each
  /// time it wants nothing drawn.
  Stream<bool> get visibility => _visibility.stream;

  /// Whether the high-contrast colours are on, each time the main screen says.
  Stream<bool> get highContrasts => _highContrasts.stream;

  /// Each waveform frame: `progress` and `selectedTrack`, and `samples` as a
  /// `Float32List` only when the peaks changed.
  Stream<Map<Object?, Object?>> get waveforms => _waveforms.stream;

  /// Each performance readout map.
  Stream<Map<Object?, Object?>> get readouts => _readouts.stream;

  /// Each calibration step to show, or `null` when calibration ends: the
  /// `target` to tap, in the readout's normalized coordinates, and the
  /// `label` saying which step it is. A plain record; `readout_repository`
  /// names the type.
  Stream<({({double x, double y}) target, String label})?> get calibrations =>
      _calibrations.stream;

  /// Each visible area to show the step for, until [calibrations] says
  /// otherwise.
  Stream<({int left, int top, int right, int bottom})> get calibrationAreas =>
      _calibrationAreas.stream;

  /// Publishes this end's inbox and announces it to the main screen, if the
  /// main screen is already up. If it is not, its greeting prompts the
  /// announcement later.
  void start() {
    if (_inbox != null) return;
    final inbox = _inbox = ReceivePort('segno screen link (readout)')
      ..listen(_onMessage);
    _directory.publish(screenLinkReadoutPort, inbox.sendPort);
    _announce();
  }

  /// Records that this screen has rasterized its first frame;
  /// [ScreenLinkOp.ping] is answered from then on.
  void markRastered() => _rastered = true;

  /// Tells the main screen a player touched the readout. Fire-and-forget: the
  /// next touch says the same thing.
  void sendActivity() {
    _mainPort()?.send({'op': ScreenLinkOp.activity});
  }

  /// Tells the main screen where a calibration tap landed, in the readout's
  /// normalized coordinates.
  void sendCalibrationTap(({double x, double y}) tap) {
    _mainPort()?.send({
      'op': ScreenLinkOp.calibrationTap,
      'x': tap.x,
      'y': tap.y,
    });
  }

  /// Tells the main screen a player moved a side of the visible area.
  void sendCalibrationArea(({int left, int top, int right, int bottom}) area) {
    _mainPort()?.send({
      'op': ScreenLinkOp.calibrationArea,
      'area': [area.left, area.top, area.right, area.bottom],
    });
  }

  /// Tells the main screen how the visible area's question was answered:
  /// [next] goes on to the touch targets, otherwise calibration is cancelled.
  void sendCalibrationAnswer({required bool next}) {
    _mainPort()?.send({'op': ScreenLinkOp.calibrationAnswer, 'next': next});
  }

  /// Closes the inbox and the streams. The readout screen keeps the link
  /// for its process's life; tests close it so its port does not keep the
  /// isolate alive.
  void dispose() {
    _inbox?.close();
    unawaited(_visibility.close());
    unawaited(_highContrasts.close());
    unawaited(_waveforms.close());
    unawaited(_readouts.close());
    unawaited(_calibrations.close());
    unawaited(_calibrationAreas.close());
  }

  SendPort? _mainPort() => _main ??= _directory.lookup(screenLinkMainPort);

  void _announce() {
    // An announcement means "I hold nothing": the main screen drops its diffs
    // and resends everything, so whatever is on screen now is stale.
    _main = null;
    _mainPort()?.send({'op': ScreenLinkOp.ready, 'port': _inbox!.sendPort});
  }

  void _onMessage(Object? message) {
    if (message is! Map<Object?, Object?>) return;
    switch (message['op']) {
      case ScreenLinkOp.hello:
        _announce();
      case ScreenLinkOp.show:
        _visibility.add(true);
      case ScreenLinkOp.hide:
        _visibility.add(false);
      case ScreenLinkOp.highContrast:
        _highContrasts.add(message['on'] == true);
      case ScreenLinkOp.waveform:
        final samples = unpackSamples(message['samples']);
        _waveforms.add({
          'progress': message['progress'],
          'selectedTrack': message['selectedTrack'],
          'samples': ?samples,
        });
        _ack(message['seq']);
      case ScreenLinkOp.readout:
        final map = message['readout'];
        if (map is Map<Object?, Object?>) _readouts.add(map);
        _ack(message['seq']);
      case ScreenLinkOp.ping:
        if (_rastered) _ack(message['seq']);
      case ScreenLinkOp.calibrationArea:
        final area = unpackInsets(message['area']);
        if (area != null) _calibrationAreas.add(area);
      case ScreenLinkOp.calibrate:
        final target = message['target'];
        final label = message['label'];
        _calibrations.add(
          target is List && target.length == 2 && target.every((v) => v is num)
              ? (
                  target: (
                    x: (target[0] as num).toDouble(),
                    y: (target[1] as num).toDouble(),
                  ),
                  label: label is String ? label : '',
                )
              : null,
        );
    }
  }

  void _ack(Object? seq) {
    if (seq is! int) return;
    _mainPort()?.send({'op': ScreenLinkOp.ack, 'seq': seq});
  }
}
