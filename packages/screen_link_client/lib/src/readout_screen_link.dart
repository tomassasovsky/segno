import 'dart:async';
import 'dart:isolate';

import 'package:screen_link_client/src/screen_link.dart';

/// A touch calibration step on the readout: the `target` to tap, in the
/// readout's normalized coordinates, and the `label` saying which step it is.
typedef ReadoutCalibration = ({({double x, double y}) target, String label});

/// The readout's end of the screen link: what the main screen pushes, as
/// the wire's plain maps, and the way back for a touch on the readout.
///
/// Each stream delivers synchronously, while the message is being handled,
/// so whatever a listener does with a frame or a readout is done before the
/// main screen is told it landed.
class ReadoutScreenLink {
  /// Creates a [ReadoutScreenLink]; nothing is published until [start].
  new({this._directory = const IsolateNameServerDirectory()});

  final PortDirectory _directory;
  ReceivePort? _inbox;
  SendPort? _main;
  var _rastered = false;

  final _visibility = StreamController<bool>.broadcast(sync: true);
  final _waveforms = StreamController<Map<Object?, Object?>>.broadcast(
    sync: true,
  );
  final _readouts = StreamController<Map<Object?, Object?>>.broadcast(
    sync: true,
  );
  final _refusals = StreamController<Object?>.broadcast(sync: true);
  final _calibrations = StreamController<ReadoutCalibration?>.broadcast(
    sync: true,
  );

  /// `true` each time the main screen wants the readout drawn, `false` each
  /// time it wants nothing drawn.
  Stream<bool> get visibility => _visibility.stream;

  /// Each waveform frame: `progress` and `selectedTrack`, and `samples` as a
  /// `Float32List` only when the peaks changed.
  Stream<Map<Object?, Object?>> get waveforms => _waveforms.stream;

  /// Each performance readout map.
  Stream<Map<Object?, Object?>> get readouts => _readouts.stream;

  /// The wire name of each command the main screen refused.
  Stream<Object?> get refusals => _refusals.stream;

  /// Each calibration step to show, or `null` when calibration ends.
  Stream<ReadoutCalibration?> get calibrations => _calibrations.stream;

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

  /// Sends the [command] map to the main screen, which applies it.
  /// Fire-and-forget: the result comes back in the next readout push, and a
  /// refusal the player needs to hear on [refusals].
  void sendCommand(Map<String, Object?> command) {
    _mainPort()?.send({'op': ScreenLinkOp.command, 'command': command});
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

  /// Closes the inbox and the streams. The readout screen keeps the link
  /// for its process's life; tests close it so its port does not keep the
  /// isolate alive.
  void dispose() {
    _inbox?.close();
    unawaited(_visibility.close());
    unawaited(_waveforms.close());
    unawaited(_readouts.close());
    unawaited(_refusals.close());
    unawaited(_calibrations.close());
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
      case ScreenLinkOp.refused:
        _refusals.add(message['refusal']);
      case ScreenLinkOp.ping:
        if (_rastered) _ack(message['seq']);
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
