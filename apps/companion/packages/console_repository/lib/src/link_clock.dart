import 'dart:async';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/src/console_clock.dart';
import 'package:console_repository/src/link_delay.dart';

/// Keeps the console's time beside this device's, and with it the loops.
class LinkClock implements ConsoleClock {
  /// Creates a [LinkClock] over [_read], this device's time in µs.
  new(this._read);

  static const int _burst = 8;
  static const Duration _burstPause = Duration(milliseconds: 50);
  static const Duration _pause = Duration(seconds: 1);

  final int Function() _read;
  final StreamController<void> _changes = StreamController.broadcast();
  final Map<int, Uint8List> _pictures = {};

  ClockSync _sync = ClockSync();
  LinkDelayMeter _meter = LinkDelayMeter();

  /// What says a question to the console, while a link is there.
  void Function(ClientMessage message)? _ask;
  Timer? _next;
  int _soon = 0;

  /// The anchors of this link, on the console's time.
  Anchors? _anchors;

  /// The anchors on this device's time. They stay when the link goes: the
  /// music goes on.
  Anchors? _here;

  ({String boot, int revision})? _epoch;

  @override
  int get now => _read();

  @override
  ({String boot, int revision})? get epoch => _epoch;

  @override
  LinkDelay? get delay => _ask == null ? null : _meter.delayAt(now);

  @override
  LoopAnchor? get loop => _here?.loop;

  @override
  LoopAnchor? track(int channel) => _here?.tracks[channel];

  @override
  Uint8List? picture(int channel) => _pictures[channel];

  @override
  Stream<void> get changes => _changes.stream;

  /// Whether the console's time is known on this link.
  bool get known => _sync.offsetMicros != null;

  /// The console's time now. Only right once it is [known].
  int get consoleNow => now + (_sync.offsetMicros ?? 0);

  /// A new link is there, which takes questions through [ask].
  void start(void Function(ClientMessage message) ask) {
    _ask = ask;
    _sync = ClockSync();
    _meter = LinkDelayMeter();
    _anchors = null;
    measure();
  }

  /// The app is on the screen again. The delay starts over, because the time
  /// that this device slept is not the link's.
  void resumed() {
    _meter = LinkDelayMeter();
    measure();
  }

  /// The link is gone.
  void stop() {
    _ask = null;
    _next?.cancel();
  }

  /// Asks several times at once: the clock may be wrong.
  void measure() {
    _soon = _burst;
    _askNow();
  }

  void _askNow() {
    _next?.cancel();
    final ask = _ask;
    if (ask == null) return;
    final at = now;
    _meter.asked(at);
    ask(ClockAsk(at));
    if (_soon > 0) _soon--;
    _next = Timer(_soon > 0 ? _burstPause : _pause, _askNow);
  }

  /// The console answered a question. [at] is when it was heard.
  void answered(ClockReply reply, {required int at}) {
    final ClockReply(:t1, :t2, :t3) = reply;
    _sync.add(t1: t1, t2: t2, t3: t3, t4: at);
    _meter.answered(t1, at: at, delay: (at - t1) - (t3 - t2));
    _place();
  }

  /// The console said where the loops are.
  void anchored(Anchors anchors) {
    _anchors = anchors;
    _place();
  }

  /// Puts the anchors on this device's time. The first ones can come before
  /// that time is known.
  void _place() {
    final offset = _sync.offsetMicros;
    final anchors = _anchors;
    if (offset == null || anchors == null) return;
    LoopAnchor move(LoopAnchor anchor) => LoopAnchor(
      at: anchor.at - offset,
      position: anchor.position,
      lapMicros: anchor.lapMicros,
      running: anchor.running,
      reversed: anchor.reversed,
    );
    final loop = anchors.loop;
    final here = Anchors(
      at: anchors.at - offset,
      loop: loop == null ? null : move(loop),
      tracks: {
        for (final MapEntry(key: channel, :value) in anchors.tracks.entries)
          channel: move(value),
      },
    );
    if (here == _here) return;
    _here = here;
    _changes.add(null);
  }

  /// The console sent the picture of a track.
  void pictured(Wave wave) {
    if (wave.peaks.isEmpty) {
      _pictures.remove(wave.channel);
    } else {
      _pictures[wave.channel] = wave.peaks;
    }
    _changes.add(null);
  }

  /// The loops belong to [epoch] now. What was there of another one stays: the
  /// console may have sent the new loops first.
  void turn(({String boot, int revision}) epoch) {
    if (epoch == _epoch) return;
    _epoch = epoch;
    _changes.add(null);
  }

  /// Forgets the loops and their pictures.
  void clear() {
    _epoch = null;
    _anchors = null;
    _here = null;
    _pictures.clear();
    _changes.add(null);
  }

  /// Ends it for good.
  void close() {
    stop();
    unawaited(_changes.close());
  }
}
