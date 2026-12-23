import 'dart:isolate';
import 'dart:typed_data';

/// Where each end of the screen link publishes its inbox.
///
/// The two screens are two Flutter engines in one process, and therefore two
/// isolate groups in one Dart VM. They cannot share objects, but they share the
/// VM's isolate name registry, so each end publishes a [SendPort] under a fixed
/// name and looks the other end's up. The app's is over `dart:ui`'s isolate
/// name registry, which this package does not import.
abstract interface class PortDirectory {
  /// The port published under [name], or `null` when none is.
  SendPort? lookup(String name);

  /// Publishes [port] under [name], replacing anything published there before.
  void publish(String name, SendPort port);
}

/// The name the main screen publishes its inbox under.
const screenLinkMainPort = 'segno.screen.main';

/// The name the readout screen publishes its inbox under.
const screenLinkReadoutPort = 'segno.screen.readout';

/// The message kinds on the screen link. Every message is a map whose `op` key
/// holds one of these.
abstract final class ScreenLinkOp {
  /// Main to readout: "I am up; announce yourself."
  static const hello = 'hello';

  /// Readout to main: "I am up and hold nothing", carrying the readout's inbox
  /// under `port`.
  static const ready = 'ready';

  /// Main to readout: draw the readout.
  static const show = 'show';

  /// Main to readout: draw nothing (the readout preference is off).
  static const hide = 'hide';

  /// Main to readout: whether the high-contrast colours are on, under `on`.
  /// Sent whether or not the readout is drawn, because calibration is drawn
  /// there either way.
  static const highContrast = 'highContrast';

  /// Main to readout: one waveform frame, with `seq`, `progress`,
  /// `selectedTrack` and, only when the peaks changed, `samples`.
  static const waveform = 'waveform';

  /// Main to readout: a performance readout map under `readout`, with `seq`.
  static const readout = 'readout';

  /// Readout to main: the message carrying `seq` has been applied.
  static const ack = 'ack';

  /// Main to readout: "are you drawing?", with `seq`. The readout acks it only
  /// once it has rasterized its first frame, so an answer means the 7" draws.
  /// The boot health gate counts the answers (#976).
  static const ping = 'ping';

  /// Readout to main: a player touched the readout, which wakes an
  /// idle-dimmed console like a touch on the main screen.
  static const activity = 'activity';

  /// Main to readout: touch calibration of the readout's own touchscreen.
  /// `target` is the point to tap, `[x, y]` in the readout's normalized
  /// coordinates, and `label` says which step it is; a `null` target ends
  /// calibration and the readout goes back to what it was showing.
  static const calibrate = 'calibrate';

  /// Readout to main: a tap during calibration, `x` and `y` in the readout's
  /// normalized coordinates.
  static const calibrationTap = 'calibrationTap';

  /// Both ways: the visible area being calibrated, `area` as
  /// `[left, top, right, bottom]` in whole panel pixels. Main to readout it
  /// shows the step with its line there; readout to main a player moved a
  /// side.
  static const calibrationArea = 'calibrationArea';

  /// Readout to main: the answer to the visible area's question, `next` true
  /// for the touch targets and false to cancel.
  static const calibrationAnswer = 'calibrationAnswer';
}

/// A copy of [value] that a [SendPort] can carry between isolate groups.
///
/// Engines in one process do not share code in the VM's sense, so a message
/// between them may only hold null, booleans, numbers, strings, lists and maps
/// made by literals or by the plain constructors, [TransferableTypedData] and
/// [SendPort]s. An unmodifiable or typed list nested in a readout map would
/// make [SendPort.send] throw, so maps and lists are rebuilt as plain literals
/// rather than trusted. A typed list therefore arrives as a plain list of its
/// numbers; bulk data that should stay compact goes through [packSamples]
/// instead.
///
/// Throws [ArgumentError] for anything else, at the sender, where the stack
/// still says which field it was.
Object? sendableCopy(Object? value) => switch (value) {
  null || bool() || num() || String() => value,
  TransferableTypedData() || SendPort() => value,
  Map<Object?, Object?>() => <Object?, Object?>{
    for (final MapEntry(:key, :value) in value.entries)
      sendableCopy(key): sendableCopy(value),
  },
  List<Object?>() => <Object?>[for (final item in value) sendableCopy(item)],
  _ => throw ArgumentError.value(
    value,
    'value',
    'cannot cross between engines: ${value.runtimeType}',
  ),
};

/// The insets [value] carries as `[left, top, right, bottom]`; `null` for
/// anything else.
({int left, int top, int right, int bottom})? unpackInsets(Object? value) =>
    switch (value) {
      [final int left, final int top, final int right, final int bottom] => (
        left: left,
        top: top,
        right: right,
        bottom: bottom,
      ),
      _ => null,
    };

/// Packs waveform peaks for the link: a [Float32List] cannot cross between
/// isolate groups, but its bytes can.
TransferableTypedData packSamples(Float32List samples) =>
    TransferableTypedData.fromList([samples]);

/// Unpacks what [packSamples] packed. Anything else yields `null`, so a garbled
/// frame keeps the peaks already on screen.
Float32List? unpackSamples(Object? packed) {
  if (packed is! TransferableTypedData) return null;
  return packed.materialize().asFloat32List();
}
