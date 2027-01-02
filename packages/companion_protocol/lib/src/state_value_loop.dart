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
  factory fromJson(Map<String, Object?> json) {
    final timings = json.readNumbered<String>('ownTimings');
    return RecordingInfo(
      ownTimings: {
        for (final MapEntry(key: channel, value: name) in timings.entries)
          channel: {'timing': name}.readEnum('timing', RecordTiming.values),
      },
      countIn: json.read('countIn'),
      onSound: json.read('onSound'),
      overdubs: json.read('overdubs'),
      bars: json.read('bars'),
      ownBars: json.readNumbered('ownBars'),
      end: json.readEnum('end', FirstLoopEnd.values),
      fade: json.read('fade'),
      ownFades: json.readNumbered('ownFades'),
    );
  }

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
    'ownTimings': numberedJson({
      for (final MapEntry(key: channel, value: timing) in ownTimings.entries)
        channel: timing.name,
    }),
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
