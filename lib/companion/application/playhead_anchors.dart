import 'dart:math' as math;

import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';

/// Says where the loops are, only when the companion app can no longer work
/// it out from what it was told.
class PlayheadAnchors {
  /// How far, in µs, a drawn playhead may be from the real one.
  static const _drift = 30000;

  /// How long, in µs, an anchor of a moving loop is trusted.
  static const _refresh = 2000000;

  /// The part of a round that counts as a new length. A loop on a MIDI clock
  /// changes its rate by less than this all the time, which [_drift] catches.
  static const _newLap = .001;

  Anchors? _now;

  /// What was said last. Nobody is told that there is no loop yet.
  Anchors _said = const Anchors(at: 0, tracks: {});
  int? _session;

  /// Takes in where [playhead] is at [at] in console time (µs), over [state].
  void follow(LooperState state, Playhead playhead, {required int at}) {
    final rate = state.status.sampleRate;
    LoopAnchor? anchor({
      required double position,
      required double frames,
      required bool running,
      bool reversed = false,
    }) => rate <= 0 || frames <= 0
        ? null
        : LoopAnchor(
            at: at,
            position: position % 1,
            lapMicros: (frames * Duration.microsecondsPerSecond / rate).round(),
            running: running,
            reversed: reversed,
          );
    _now = Anchors(
      at: at,
      loop: anchor(
        position: playhead.loop,
        frames: state.transport.masterLengthFrames.toDouble(),
        // The shared clock moves while any track does.
        running: state.isPlaying,
      ),
      tracks: {
        for (final track in state.tracks)
          // A take that still grows has no round yet.
          if (track.hasContent &&
              track.state != TrackState.recording &&
              track.headRate > 0)
            track.channel: ?anchor(
              position: playhead.track(track.channel),
              frames: track.lengthFrames / track.headRate,
              running: track.isRunning,
              reversed: track.reversed,
            ),
      },
    );
  }

  /// Where the loops are, or null when what was said before still holds.
  /// [session] is the open session's revision.
  Anchors? next({required int session}) {
    final now = _now;
    final same = session == (_session ??= session);
    if (now == null || (same && _holds(_said, now))) return null;
    _session = session;
    return _said = now;
  }

  static bool _holds(Anchors said, Anchors now) {
    if (said.tracks.length != now.tracks.length ||
        !_follows(said.loop, now.loop)) {
      return false;
    }
    for (final MapEntry(key: channel, value: track) in now.tracks.entries) {
      if (!_follows(said.tracks[channel], track)) return false;
    }
    final moves =
        (now.loop?.running ?? false) ||
        now.tracks.values.any((track) => track.running);
    return !moves || now.at - said.at < _refresh;
  }

  /// Whether [said] still leads to [now].
  static bool _follows(LoopAnchor? said, LoopAnchor? now) {
    if (said == null || now == null) return said == now;
    if (said.running != now.running ||
        said.reversed != now.reversed ||
        (said.lapMicros - now.lapMicros).abs() > now.lapMicros * _newLap) {
      return false;
    }
    final apart = (said.positionAt(now.at) - now.position).abs();
    return math.min(apart, 1 - apart) * now.lapMicros <= _drift;
  }
}
