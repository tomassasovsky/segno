import 'dart:async';

import 'package:pedal_repository/src/pedal_ambient_light.dart';
import 'package:pedal_repository/src/pedal_button.dart';
import 'package:pedal_repository/src/pedal_ctrl.dart';
import 'package:pedal_repository/src/pedal_event.dart';
import 'package:pedal_repository/src/pedal_link.dart';
import 'package:pedal_repository/src/pedal_link_codec.dart';
import 'package:pedal_repository/src/pedal_link_message.dart';
import 'package:pedal_repository/src/pedal_power.dart';
import 'package:pedal_repository/src/pedal_state_frame.dart';

/// Whether the console board is on the other end of the link.
///
/// Decided by traffic, not by opening a port: the board says hello every
/// [PedalLinkCodec.helloIntervalMs], and the link counts as [connected] from
/// the first hello until none has arrived for `PedalRepository.helloTimeout`.
enum PedalLinkStatus {
  /// No board has been heard from (yet, or for a while).
  disconnected,

  /// The board is talking and speaks this build's link protocol.
  connected,

  /// The board is talking, but its hello names a link protocol this build
  /// does not speak: its firmware and this app were built against different
  /// revisions of `pedal_link.h`. The repository then drops its footswitch
  /// and encoder messages (a reordered button table could map a stomp onto
  /// Clear) and sends it no frames, until one side is updated.
  incompatible,
}

/// Owns the pedal link: turns inbound board messages into [PedalEvent]s,
/// tracks whether the board is alive, and pushes [PedalStateFrame]s out.
/// Hardware-free: everything native is behind the [PedalLink].
///
/// Liveness is one mechanism, driven by the board: every hello is answered
/// with the last pushed frame, so a board that just (re)connected — or that
/// missed a frame — is current within a second, and its own frame watchdog
/// sees traffic while segno runs. A frame identical to the last one is not
/// sent again, so callers push freely.
///
/// [status], [firmwareVersion] and [protocolVersion] are read off the last
/// hello heard: there is
/// no separate status to keep in step with it.
class PedalRepository {
  /// Creates a [PedalRepository] over [link].
  ///
  /// [clock] stamps button events for the cubit's tap / long-press timing; it
  /// defaults to a monotonic stopwatch. [helloTimeout] is how long the board
  /// may stay silent before the link reads as disconnected: three hellos, so
  /// one lost on the wire does not flap the status. [_log] receives one line
  /// per link status change — the app hands it its persistent log, so a dark
  /// panel has a breadcrumb.
  new(
    PedalLink link, {
    Duration Function()? clock,
    this.helloTimeout = const Duration(
      milliseconds: 3 * PedalLinkCodec.helloIntervalMs,
    ),
    this._log,
  }) : _link = link {
    final stopwatch = Stopwatch()..start();
    _clock = clock ?? (() => stopwatch.elapsed);
    _inboundSub = _link.inbound.listen(_onMessage);
  }

  final PedalLink _link;
  final void Function(String message)? _log;
  late final Duration Function() _clock;
  late final StreamSubscription<PedalLinkMessage> _inboundSub;

  /// How long without a hello before the board counts as gone.
  final Duration helloTimeout;

  final StreamController<PedalEvent> _events =
      StreamController<PedalEvent>.broadcast();
  final StreamController<PedalLinkStatus> _statusChanges =
      StreamController<PedalLinkStatus>.broadcast();

  /// The last hello heard, or `null` while the board is quiet.
  HelloMessage? _hello;

  PedalPowerSupply? _powerSupply;
  final StreamController<PedalPowerSupply?> _powerSupplyChanges =
      StreamController<PedalPowerSupply?>.broadcast();

  /// What the console's USB-C supply negotiated, from the board's last
  /// PD_STATUS while it is connected; `null` otherwise.
  PedalPowerSupply? get powerSupply => _powerSupply;

  /// Changes to [powerSupply], including back to `null` when the board goes.
  Stream<PedalPowerSupply?> get powerSupplyChanges =>
      _powerSupplyChanges.stream;

  PedalAmbientLight? _ambientLight;
  final StreamController<PedalAmbientLight?> _ambientLightChanges =
      StreamController<PedalAmbientLight?>.broadcast();

  /// The light sensor's last report while a board that sends one is
  /// connected (firmware 2.7 and later, #1564); `null` otherwise, including
  /// from an older board, which says nothing about a sensor.
  PedalAmbientLight? get ambientLight => _ambientLight;

  /// Changes to [ambientLight], including back to `null` when the board goes.
  Stream<PedalAmbientLight?> get ambientLightChanges =>
      _ambientLightChanges.stream;

  Map<PedalCtrlInput, PedalCtrlReading> _ctrl = const {};

  /// What each contact of the CTRL jacks last reported while the board is
  /// connected. It changes with each [CtrlChanged] and each [statusChanges].
  Map<PedalCtrlInput, PedalCtrlReading> get ctrl => _ctrl;

  PedalStateFrame? _lastFrame;
  final StreamController<PedalStateFrame> _frames =
      StreamController<PedalStateFrame>.broadcast();

  /// The canonical frame published by control, even without a connected board.
  /// Null only before the first projection; no surface should re-project it.
  PedalStateFrame? get lastFrame => _lastFrame;

  /// Changes to the canonical frame, including the final dark goodbye frame.
  Stream<PedalStateFrame> get frames => _frames.stream;
  Timer? _helloWatchdog;
  bool _goodbye = false;

  /// While the [goodbye] mark is held: the newest frame control published,
  /// for [resume] to show. Null when it has published none.
  PedalStateFrame? _heldFrame;
  bool _disposed = false;

  /// Decoded pedal inputs (button presses/releases, encoder detents and
  /// push-switch presses/releases).
  Stream<PedalEvent> get events => _events.stream;

  /// Link status transitions. Also fires, with the same status, when a
  /// talking board announces a different firmware version — the board was
  /// reflashed under a running app.
  Stream<PedalLinkStatus> get statusChanges => _statusChanges.stream;

  /// The current link status.
  PedalLinkStatus get status => switch (_hello) {
    null => PedalLinkStatus.disconnected,
    HelloMessage(protocolVersion: PedalLinkCodec.protocolVersion) =>
      PedalLinkStatus.connected,
    HelloMessage() => PedalLinkStatus.incompatible,
  };

  /// The firmware version the board announced (`major.minor`) while it is
  /// talking, or `null` while it is not.
  String? get firmwareVersion => _hello?.firmwareVersion;

  /// The link protocol the board's hello names while it is talking, or
  /// `null` while it is not. Reported even when it is not this build's
  /// ([PedalLinkStatus.incompatible]): that is when it is worth reading.
  int? get protocolVersion => _hello?.protocolVersion;

  /// Traffic is trusted only after a live, compatible hello. A stale or
  /// unknown button table could map a stomp onto Clear.
  bool get _connected => !_disposed && status == PedalLinkStatus.connected;

  /// Sends [frame] to the board unless it is the frame already showing, and
  /// remembers it as the frame every later hello is answered with. Recorded
  /// but not sent until the board is [PedalLinkStatus.connected]; after
  /// [goodbye] only kept, for [resume]. Every frame carries the current
  /// [setDimmed] state.
  void pushState(PedalStateFrame frame) {
    final stamped = frame.dimmed == _dimmed
        ? frame
        : frame.copyWith(dimmed: _dimmed);
    if (_disposed) return;
    if (_goodbye) {
      _heldFrame = stamped;
      return;
    }
    if (stamped == _lastFrame) return;
    _lastFrame = stamped;
    _frames.add(stamped);
    if (_connected) _link.send(StateMessage(stamped));
    _logLights(stamped);
  }

  /// At most this many `pedal frame:` lines a second, so a loop that changes
  /// the lights quickly cannot flood the log.
  static const maxLightLinesPerSecond = 20;

  String? _lightsLogged;
  Duration? _lightWindowStart;
  int _lightLines = 0;
  int _lightsSkipped = 0;

  /// Logs what [frame] lights when it differs from the last line (#1957):
  /// the mode, the ring, and each lit switch with its colour. The fields that
  /// move on their own (loop length, master gain, the queued fill) are left
  /// out, so a steady loop writes nothing.
  void _logLights(PedalStateFrame frame) {
    final log = _log;
    if (log == null) return;
    final lights = describePedalLights(frame);
    if (lights == _lightsLogged) return;
    _lightsLogged = lights;
    final now = _clock();
    final start = _lightWindowStart;
    if (start == null || now - start >= const Duration(seconds: 1)) {
      _lightWindowStart = now;
      _lightLines = 0;
    }
    if (_lightLines >= maxLightLinesPerSecond) {
      _lightsSkipped++;
      return;
    }
    _lightLines++;
    final skipped = _lightsSkipped;
    _lightsSkipped = 0;
    log(
      'pedal frame: $lights'
      '${skipped > 0 ? ' ($skipped changes before this not logged)' : ''}',
    );
  }

  /// Tells the board how far a clear-track hold on [button] has run, so its
  /// pill fills red from both ends (#1534); no [button] ends the fill. Sent
  /// only to a connected board and never after [goodbye]. Not replayed on a
  /// hello: the caller sends one every [PedalLinkCodec.clearHoldIntervalMs]
  /// while the hold runs, and the board drops a fill that stops arriving.
  void showClearHold(PedalButton? button, {int progress = 0}) {
    if (_disposed || _goodbye || !_connected) return;
    _link.send(ClearHoldMessage(button: button, progress: progress));
  }

  int _ledLevel = PedalLinkCodec.ledLevelFull;
  bool _ledLevelSet = false;

  /// How bright the console's pills and ring are, `1`..`255` of full
  /// (#1564). Sent at once to a connected board when it changes. Once it has
  /// been set, even to full, it is sent again ahead of the state frame that
  /// answers every hello, so a board that restarted, missed one, or was left
  /// dimmed by an earlier run is back on it within a second; until then a
  /// board shows full brightness by itself and hears nothing of it. A board
  /// that predates the message stays at full.
  int get ledLevel => _ledLevel;

  /// Sets [ledLevel].
  void setLedLevel(int level) {
    RangeError.checkValueInInterval(
      level,
      1,
      PedalLinkCodec.ledLevelFull,
      'level',
    );
    // Set once, even to full, the level is replayed on every hello: a board
    // the last run left dimmed comes back to what this run says.
    final changed = level != _ledLevel || !_ledLevelSet;
    _ledLevel = level;
    _ledLevelSet = true;
    if (!changed) return;
    if (_disposed || _goodbye || !_connected) return;
    _link.send(LedLevelMessage(level));
  }

  bool _dimmed = false;

  /// Whether the console sat idle and the app dimmed the screens. The board
  /// dims its LEDs with them (#1349): the current frame is sent again with
  /// the flag, and every later frame carries it.
  void setDimmed({required bool dimmed}) {
    if (dimmed == _dimmed) return;
    _dimmed = dimmed;
    final last = _goodbye ? _heldFrame : _lastFrame;
    if (last != null) pushState(last);
  }

  /// Darkens the console for a shutdown and holds the mark: from here on
  /// no frame is sent, so nothing — a last looper poll, a stomp made
  /// out of habit — re-lights a panel whose host is halting. Hellos are
  /// still answered, with the goodbye frame, so a board that missed it goes
  /// dark on the next one.
  ///
  /// Inbound stomps are deliberately NOT swallowed. Blocking them as well
  /// makes a goodbye that turns out to be wrong — a halt that never
  /// happens — indistinguishable from a broken link: no frames, no events,
  /// no log line, and no way back short of a restart. Dropping the frames is
  /// what holds the mark; the events can do no harm on a console that is
  /// going down, and they leave a trace if it is not.
  void goodbye() {
    if (_disposed || _goodbye) return;
    _heldFrame = _lastFrame;
    pushState(PedalStateFrame.blank(goodbye: true));
    _goodbye = true;
    _log?.call('pedal link: goodbye mark held; frames stop here');
  }

  /// Undoes [goodbye] when the halt did not happen and the console stays on:
  /// frames are sent again, starting with the newest one published while the
  /// mark was held. Does nothing when no mark is held.
  void resume() {
    if (_disposed || !_goodbye) return;
    _goodbye = false;
    final held = _heldFrame ?? PedalStateFrame.blank();
    _heldFrame = null;
    // The level could change under the mark, which sends none.
    if (_ledLevelSet && _connected) _link.send(LedLevelMessage(_ledLevel));
    pushState(held);
    _log?.call('pedal link: goodbye mark undone; frames resume');
  }

  void _onMessage(PedalLinkMessage message) {
    switch (message) {
      case ButtonMessage(:final button, :final pressed):
        if (!_connected) return;
        _emit(
          pressed
              ? ButtonPressed(button, timestamp: _clock())
              : ButtonReleased(button, timestamp: _clock()),
        );
      case EncoderMessage(:final delta):
        if (!_connected) return;
        _emit(EncoderDelta(delta));
      case EncoderButtonMessage(:final pressed):
        if (!_connected) return;
        _emit(
          pressed
              ? EncoderPressed(timestamp: _clock())
              : EncoderReleased(timestamp: _clock()),
        );
      case CtrlMessage(:final jack, :final contact, :final kind, :final value):
        if (!_connected) return;
        _onCtrl(jack, contact, kind, value);
      case PdStatusMessage(:final supply):
        if (!_connected) return;
        _setPowerSupply(supply);
      case AmbientLightMessage(:final light):
        if (!_connected) return;
        _setAmbientLight(light);
      case HelloMessage():
        _onHello(message);
      case StateMessage() || ClearHoldMessage() || LedLevelMessage():
        break; // outbound; a board never sends one
    }
  }

  void _onHello(HelloMessage hello) {
    _helloWatchdog?.cancel();
    _helloWatchdog = Timer(helloTimeout, _onHelloTimeout);
    _setHello(
      hello,
      () => hello.protocolVersion == PedalLinkCodec.protocolVersion
          ? 'firmware ${hello.firmwareVersion}'
          : 'firmware ${hello.firmwareVersion} speaks link protocol '
                '${hello.protocolVersion}, this build speaks '
                '${PedalLinkCodec.protocolVersion}',
    );
    // Answer every hello with the current frame: the reconnect re-push and
    // the keep-alive in one place, paced by the board.
    // The level goes first, with or without a frame to follow: a board with
    // no frame showing applies it at once, so a reconnect never lights full
    // and fades down.
    if (status != PedalLinkStatus.connected) return;
    if (_ledLevelSet && !_goodbye) _link.send(LedLevelMessage(_ledLevel));
    final frame = _lastFrame;
    if (frame != null) _link.send(StateMessage(frame));
  }

  void _onHelloTimeout() {
    _setHello(null, () => 'no hello for ${helloTimeout.inMilliseconds} ms');
  }

  void _onCtrl(
    PedalCtrlJack jack,
    PedalCtrlContact contact,
    PedalCtrlKind kind,
    int raw,
  ) {
    // Calibration belongs to the confirmed External setup. The wire layer
    // reports only actual samples, never a cached or auto-learned movement.
    _ctrl = Map.unmodifiable({
      for (final MapEntry(key: input, value: reading) in _ctrl.entries)
        // Nothing on the jack covers both contacts, and the ring of an
        // expression pedal is no switch.
        if (input.jack != jack ||
            kind == PedalCtrlKind.switchPedal ||
            (kind == PedalCtrlKind.expression &&
                input.contact != PedalCtrlContact.ring))
          input: reading,
      if (kind != PedalCtrlKind.none)
        PedalCtrlInput(jack, contact): PedalCtrlReading(kind: kind, value: raw),
    });
    _emit(CtrlChanged(jack: jack, contact: contact, kind: kind, value: raw));
  }

  /// Records the latest hello (or, with `null`, its absence) and announces
  /// the status when the hello differs from the last one — a new status, or
  /// the same status from a board that now names another firmware version.
  /// [why] is the log line's detail, built only when a line is written.
  void _setHello(HelloMessage? hello, String Function() why) {
    if (hello == _hello) return;
    _hello = hello;
    if (status != PedalLinkStatus.connected) _ctrl = const {};
    _log?.call('pedal link: ${status.name} (${why()})');
    if (!_statusChanges.isClosed) _statusChanges.add(status);
    // The sensor report belongs to that board and firmware: a new hello
    // (another status, or a reflash under the running app) starts it over,
    // and a board that still has the sensor says so within a second.
    _setAmbientLight(null);
    if (status != PedalLinkStatus.connected) _setPowerSupply(null);
  }

  void _setAmbientLight(PedalAmbientLight? light) {
    if (light == _ambientLight) return;
    final was = _ambientLight;
    _ambientLight = light;
    // A line when the sensor comes or goes, not every reading.
    if (light != null && was?.sensor != light.sensor) {
      _log?.call('pedal link: light sensor ${light.sensor.name}');
    }
    if (!_ambientLightChanges.isClosed) _ambientLightChanges.add(light);
  }

  void _setPowerSupply(PedalPowerSupply? supply) {
    if (supply == _powerSupply) return;
    _powerSupply = supply;
    if (supply != null) _log?.call('pedal link: power $supply');
    if (!_powerSupplyChanges.isClosed) _powerSupplyChanges.add(supply);
  }

  void _emit(PedalEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  /// Cancels the inbound subscription, releases the link, and closes the
  /// streams. Idempotent.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _helloWatchdog?.cancel();
    _setHello(null, () => 'link released');
    await _inboundSub.cancel();
    await _link.dispose();
    await _events.close();
    await _statusChanges.close();
    await _frames.close();
    await _powerSupplyChanges.close();
    await _ambientLightChanges.close();
  }
}

/// What [frame] lights, in one line (#1957): the mode, the looper mode, the
/// ring colour, each lit switch with its colour, and the flags that change
/// the board's look. Fields that move on their own (loop length, master
/// gain, the queued fill) are not in it.
String describePedalLights(PedalStateFrame frame) {
  final lit = [
    for (final button in PedalButton.values)
      if (frame.activeButtonMask & (1 << button.index) != 0)
        '${button.name}:${frame.colorFor(button)}',
  ];
  return [
    'mode=${frame.mode.name}',
    'looper=${frame.looperMode.name}',
    'ring=${frame.globalColor.name}',
    'bank=${frame.activeBank}',
    'track=${frame.selectedTrack}',
    'lit=[${lit.join(' ')}]',
    if (frame.queuedButton != null) 'queued=${frame.queuedButton!.name}',
    if (frame.countingIn) 'countIn',
    if (frame.clearFadeActive) 'clearFade',
    if (frame.performanceArmed) 'performance',
    if (frame.dimmed) 'dimmed',
    if (frame.isGoodbye) 'goodbye',
  ].join(' ');
}
