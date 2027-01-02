part of 'loop_cubit.dart';

/// What a track can have of its own.
enum LoopSetting { timing, length, layers, once, tempo, pitch, quantize }

/// How loops record and play, for all tracks or for the chosen one.
class const LoopState({
  /// The track whose settings show, or null for those of all tracks.
  final int? channel,
  final Map<int, TrackInfo> tracks = const {},

  /// What the inputs are called, by their ids.
  final Map<int, String> inputs = const {},

  /// Null until the console says it.
  final RecordingInfo? recording,
  final PlaybackInfo? playback,
  final ClickInfo? click,
  final double? clickPan,

  /// The bars that a first loop gets when its length is set again.
  final int setBars = LoopState.firstBars,

  final LooperMode? mode,

  /// What a switch to another mode does, and what the tracks are in this one.
  final LoopModesInfo? modes,

  /// The switch of the mode that was the last change of the player.
  final ModeChanged? changed,
}) extends Equatable {
  static const int firstBars = 4;
  static const int mostBars = 64;

  /// Whether all tracks share one length, whatever they have of their own.
  bool get isMulti => mode == LooperMode.multi;

  TrackInfo? get track => tracks[channel];

  /// When a new take starts.
  RecordTiming? get timing => recording?.ownTimings[channel] ?? click?.timing;

  /// Whether the chosen track cannot have a length of its own now.
  bool get isLengthShared => channel != null && isMulti;

  /// The bars of a first loop, or 0 for as long as it is played.
  int? get bars => isLengthShared
      ? recording?.bars
      : recording?.ownBars[channel] ?? recording?.bars;

  /// How much older layers fade, in percent.
  int? get fade => recording?.ownFades[channel] ?? recording?.fade;

  /// Whether loops play once, and not again and again.
  bool? get once => playback?.ownOnce[channel] ?? playback?.once;

  /// Whether loops follow the tempo when it changes.
  bool? get follows => playback?.ownFollows[channel] ?? playback?.follows;

  /// What the pitch of loops does. It stays as it is while they keep their
  /// speed.
  PitchMode? get pitch => follows ?? true
      ? playback?.ownPitches[channel] ?? playback?.pitch
      : PitchMode.unchanged;

  /// Where the notes of loops move to, and how far.
  LoopQuantize? get quantize =>
      playback?.ownQuantizes[channel] ?? playback?.quantize;

  /// Whether the track at [channel] has [setting] of its own.
  bool hasOwn(LoopSetting setting, int? channel) =>
      switch (setting) {
        LoopSetting.timing => recording?.ownTimings.containsKey(channel),
        LoopSetting.length =>
          isMulti ? false : recording?.ownBars.containsKey(channel),
        LoopSetting.layers => recording?.ownFades.containsKey(channel),
        LoopSetting.once => playback?.ownOnce.containsKey(channel),
        LoopSetting.tempo => playback?.ownFollows.containsKey(channel),
        LoopSetting.pitch => playback?.ownPitches.containsKey(channel),
        LoopSetting.quantize => playback?.ownQuantizes.containsKey(channel),
      } ??
      false;

  /// How many settings the track at [channel] has of its own.
  int ownCount(int channel) =>
      LoopSetting.values.where((setting) => hasOwn(setting, channel)).length;

  @override
  List<Object?> get props => [
    channel,
    tracks,
    inputs,
    recording,
    playback,
    click,
    clickPan,
    setBars,
    mode,
    modes,
    changed,
  ];
}

/// The loop mode was switched to [mode]. Each time it is another one, also
/// when the same is done again.
class const ModeChanged(
  final LooperMode mode, {

  /// Whether loops that played stopped for it.
  required final bool stopped,

  /// The names of the tracks that were cleared for it.
  required final List<String> cleared,

  /// Whether the console can bring those back.
  required final bool canUndo,
});
