part of 'state_value.dart';

/// How loops record, apart from when a take starts on the tracks without a
/// timing of their own, which is `ClickInfo.timing`.
final class RecordingInfo extends StateValue {
  /// Creates a [RecordingInfo].
  const new({
    required this.ownTimings,
    required this.countIn,
    required this.onSound,
    required this.overdubs,
    required this.bars,
    required this.ownBars,
    required this.end,
    required this.fade,
    required this.ownFades,
  });

  /// Reads a [RecordingInfo].
  factory fromJson(Map<String, Object?> json) => RecordingInfo(
    ownTimings: json.readNumberedEnum('ownTimings', RecordTiming.values),
    countIn: json.read('countIn'),
    onSound: json.read('onSound'),
    overdubs: json.read('overdubs'),
    bars: json.read('bars'),
    ownBars: json.readNumbered('ownBars'),
    end: json.readEnum('end', FirstLoopEnd.values),
    fade: json.read('fade'),
    ownFades: json.readNumbered('ownFades'),
  );

  /// When a take starts on the tracks with a timing of their own, by their
  /// channels.
  final Map<int, RecordTiming> ownTimings;

  /// The bars that are counted before a recording: 0, 1, 2 or 4.
  final int countIn;

  /// Whether a recording starts on the first sound. Nothing is counted then.
  final bool onSound;

  /// Whether the press that ends a first loop goes on to overdub.
  final bool overdubs;

  /// The length of a first loop, 1 to 64 bars, or 0 for as long as it is
  /// played.
  final int bars;

  /// The lengths that tracks have of their own, by their channels. They
  /// count for nothing while the mode is Multi, where all tracks share
  /// [bars].
  final Map<int, int> ownBars;

  /// How a first loop with a length ends.
  final FirstLoopEnd end;

  /// How much older layers fade with each overdub, 0 to 100 percent.
  final int fade;

  /// The same for the tracks that have it of their own, by their channels.
  final Map<int, int> ownFades;

  @override
  Map<String, Object?> toJson() => {
    'ownTimings': numberedNamesJson(ownTimings),
    'countIn': countIn,
    'onSound': onSound,
    'overdubs': overdubs,
    'bars': bars,
    'ownBars': numberedJson(ownBars),
    'end': end.name,
    'fade': fade,
    'ownFades': numberedJson(ownFades),
  };

  @override
  List<Object?> get props => [
    ownTimings,
    countIn,
    onSound,
    overdubs,
    bars,
    ownBars,
    end,
    fade,
    ownFades,
  ];
}

/// How loops and tracks start, play and stop.
final class PlaybackInfo extends StateValue {
  /// Creates a [PlaybackInfo].
  const new({
    required this.start,
    required this.stop,
    required this.stopInTracks,
    required this.once,
    required this.ownOnce,
    required this.follows,
    required this.ownFollows,
    required this.pitch,
    required this.ownPitches,
    required this.quantize,
    required this.ownQuantizes,
    this.missingBeat,
  });

  /// Reads a [PlaybackInfo].
  factory fromJson(Map<String, Object?> json) => PlaybackInfo(
    start: json.readEnum('start', TrackStart.values),
    stop: json.readEnum('stop', TrackStop.values),
    stopInTracks: json.readEnum('stopInTracks', StopInTracks.values),
    once: json.read('once'),
    ownOnce: json.readNumbered('ownOnce'),
    follows: json.read('follows'),
    ownFollows: json.readNumbered('ownFollows'),
    pitch: json.readEnum('pitch', PitchMode.values),
    ownPitches: json.readNumberedEnum('ownPitches', PitchMode.values),
    quantize: json.readObject('quantize', quantizeFromJson),
    ownQuantizes: {
      for (final MapEntry(:key, :value)
          in json.readNumbered<Map<String, Object?>>('ownQuantizes').entries)
        key: quantizeFromJson(value),
    },
    missingBeat: json.readEnumOrNull('missingBeat', MissingBeat.values),
  );

  /// How a stopped track starts again.
  final TrackStart start;

  /// When a track that is stopped falls silent.
  final TrackStop stop;

  /// What STOP does in Tracks mode.
  final StopInTracks stopInTracks;

  /// Whether loops play once to their end, or again and again.
  final bool once;

  /// The same for the tracks that have it of their own, by their channels.
  final Map<int, bool> ownOnce;

  /// Whether loops follow the tempo when it changes, or keep their speed.
  final bool follows;

  /// The same for the tracks that have it of their own, by their channels.
  final Map<int, bool> ownFollows;

  /// What the pitch of a loop does that follows the tempo. One that keeps its
  /// speed keeps its pitch too.
  final PitchMode pitch;

  /// The same for the tracks that have it of their own, by their channels.
  final Map<int, PitchMode> ownPitches;

  /// Where the notes of recorded loops move to, and how far.
  final LoopQuantize quantize;

  /// The same for the tracks that have it of their own, by their channels.
  final Map<int, LoopQuantize> ownQuantizes;

  /// Why there is no beat for [quantize] now, or null while there is one.
  final MissingBeat? missingBeat;

  @override
  Map<String, Object?> toJson() => {
    'start': start.name,
    'stop': stop.name,
    'stopInTracks': stopInTracks.name,
    'once': once,
    'ownOnce': numberedJson(ownOnce),
    'follows': follows,
    'ownFollows': numberedJson(ownFollows),
    'pitch': pitch.name,
    'ownPitches': numberedNamesJson(ownPitches),
    'quantize': quantizeToJson(quantize),
    'ownQuantizes': numberedJson({
      for (final MapEntry(:key, :value) in ownQuantizes.entries)
        key: quantizeToJson(value),
    }),
    'missingBeat': ?missingBeat?.name,
  };

  @override
  List<Object?> get props => [
    start,
    stop,
    stopInTracks,
    once,
    ownOnce,
    follows,
    ownFollows,
    pitch,
    ownPitches,
    quantize,
    ownQuantizes,
    missingBeat,
  ];
}
