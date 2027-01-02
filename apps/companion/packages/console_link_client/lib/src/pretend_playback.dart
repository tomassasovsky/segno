import 'package:companion_protocol/companion_protocol.dart';

/// How loops and tracks start, play and stop on the try-out console. None of
/// it is heard there.
class PretendPlayback {
  /// How a stopped track starts again.
  TrackStart start = TrackStart.immediate;

  /// When a track that is stopped falls silent.
  TrackStop stop = TrackStop.now;

  /// What STOP does in Tracks mode.
  StopInTracks stopInTracks = StopInTracks.mute;

  bool _once = false;
  final Map<int, bool> _ownOnce = {};
  bool _follows = true;
  final Map<int, bool> _ownFollows = {};
  PitchMode _pitch = PitchMode.unchanged;
  final Map<int, PitchMode> _ownPitches = {};
  LoopQuantize _quantize = LoopQuantize.off;
  final Map<int, LoopQuantize> _ownQuantizes = {};

  /// What the app is told, while notes have no beat for [missingBeat].
  PlaybackInfo infoWith(MissingBeat? missingBeat) => PlaybackInfo(
    start: start,
    stop: stop,
    stopInTracks: stopInTracks,
    once: _once,
    ownOnce: {..._ownOnce},
    follows: _follows,
    ownFollows: {..._ownFollows},
    pitch: _pitch,
    ownPitches: {..._ownPitches},
    quantize: _quantize,
    ownQuantizes: {..._ownQuantizes},
    missingBeat: missingBeat,
  );

  /// Sets whether loops play once, on the track at [channel] or on those
  /// without a setting of their own. Returns whether it can be, as the three
  /// below do.
  bool setOnce(int? channel, {required bool? once}) =>
      _set(channel, once, _ownOnce, (once) => _once = once);

  /// Sets what loops do when the tempo changes.
  bool setFollows(int? channel, {required bool? follows}) =>
      _set(channel, follows, _ownFollows, (follows) => _follows = follows);

  /// Sets what the pitch does of a loop that follows the tempo.
  bool setPitch(int? channel, PitchMode? pitch) =>
      _set(channel, pitch, _ownPitches, (pitch) => _pitch = pitch);

  /// Sets where the notes of loops move to.
  bool setQuantize(int? channel, LoopQuantize? quantize) =>
      (quantize?.isValid ?? true) &&
      _set(channel, quantize, _ownQuantizes, (value) => _quantize = value);

  static bool _set<T extends Object>(
    int? channel,
    T? value,
    Map<int, T> own,
    void Function(T value) setDefault,
  ) {
    switch ((channel, value)) {
      case (null, null):
        return false;
      case (null, final value?):
        setDefault(value);
      case (final channel?, null):
        own.remove(channel);
      case (final channel?, final value?):
        own[channel] = value;
    }
    return true;
  }
}
